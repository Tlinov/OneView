import { EditorSelection } from "@codemirror/state";

const inlineMarkers = Object.freeze({
  bold: ["**", "**"],
  italic: ["*", "*"],
  strikethrough: ["~~", "~~"],
  "inline-code": ["`", "`"],
});

const lineCommands = new Set([
  "paragraph",
  "heading-1",
  "heading-2",
  "heading-3",
  "blockquote",
  "unordered-list",
  "ordered-list",
  "task-list",
]);

class TextDocumentFormattingMethods {
  applyFormatting(command, documentID) {
    if (!this.context || this.context.documentID !== documentID) {
      return { status: "stale", applied: false };
    }
    if (!this.isEditable || !this.isMarkdown && !(this.displayMode === "source" && this.profile.kind === "markdown")) {
      return { status: "unavailable", applied: false };
    }

    const formatted = markdownFormattingTransaction(this.view.state, command);
    if (!formatted) return { status: "unsupported", applied: false };

    this.view.dispatch({
      changes: formatted.changes,
      selection: EditorSelection.range(
        formatted.selection.anchor,
        formatted.selection.head,
      ),
      scrollIntoView: true,
    });
    this.view.focus();
    return {
      status: "applied",
      applied: true,
      selection: formatted.selection,
    };
  }
}

export const textDocumentFormattingMethods = extensionMethods(TextDocumentFormattingMethods);

export function markdownFormattingTransaction(state, command) {
  const selection = state.selection.main;
  const original = state.doc.toString();
  const formatted = formatMarkdownSelection(original, {
    anchor: selection.anchor,
    head: selection.head,
  }, command);
  if (!formatted.applied) return null;
  return {
    changes: minimalTextChange(original, formatted.source, state.lineBreak),
    selection: formatted.selection,
  };
}

export function minimalTextChange(previous, next, lineBreak = "\n") {
  const limit = Math.min(previous.length, next.length);
  let prefix = 0;
  while (prefix < limit && previous.charCodeAt(prefix) === next.charCodeAt(prefix)) prefix += 1;
  let suffix = 0;
  while (
    suffix < limit - prefix
    && previous.charCodeAt(previous.length - 1 - suffix) === next.charCodeAt(next.length - 1 - suffix)
  ) suffix += 1;
  if (prefix === previous.length && prefix === next.length) return [];
  const insert = next.slice(prefix, next.length - suffix);
  return {
    from: prefix,
    to: previous.length - suffix,
    insert: lineBreak === "\n" ? insert : insert.replaceAll("\n", lineBreak),
  };
}

export function formatMarkdownSelection(source, rawSelection, command) {
  if (typeof source !== "string" || !validSelection(rawSelection, source.length)) {
    return unchanged(source, rawSelection);
  }
  const selection = {
    anchor: rawSelection.anchor,
    head: rawSelection.head,
  };
  const markers = inlineMarkers[command];
  if (markers) return formatInline(source, selection, markers[0], markers[1]);
  if (command === "code-block") return formatCodeBlock(source, selection);
  if (lineCommands.has(command)) return formatLines(source, selection, command);
  return unchanged(source, selection);
}

function formatInline(source, selection, open, close) {
  const forward = selection.anchor <= selection.head;
  const from = Math.min(selection.anchor, selection.head);
  const to = Math.max(selection.anchor, selection.head);
  const selected = source.slice(from, to);
  const hasOuterMarkers = hasMatchingOuterMarkers(source, from, to, open, close);

  if (hasOuterMarkers) {
    const next = source.slice(0, from - open.length)
      + selected
      + source.slice(to + close.length);
    return changed(next, orientedSelection(
      forward,
      from - open.length,
      to - open.length,
    ));
  }

  if (selected.length >= open.length + close.length
      && selected.startsWith(open)
      && selected.endsWith(close)) {
    const inner = selected.slice(open.length, selected.length - close.length);
    const next = source.slice(0, from) + inner + source.slice(to);
    return changed(next, orientedSelection(forward, from, from + inner.length));
  }

  const next = source.slice(0, from) + open + selected + close + source.slice(to);
  const innerFrom = from + open.length;
  const innerTo = innerFrom + selected.length;
  return changed(next, orientedSelection(forward, innerFrom, innerTo));
}

function hasMatchingOuterMarkers(source, from, to, open, close) {
  if (from < open.length
      || source.slice(from - open.length, from) !== open
      || source.slice(to, to + close.length) !== close) {
    return false;
  }
  if (open !== "*" || close !== "*") return true;
  const leftRun = repeatedMarkerCount(source, from - 1, -1, "*");
  const rightRun = repeatedMarkerCount(source, to, 1, "*");
  return leftRun !== 2 && rightRun !== 2;
}

function repeatedMarkerCount(source, start, direction, marker) {
  let count = 0;
  for (let index = start; source[index] === marker; index += direction) count += 1;
  return count;
}

function formatCodeBlock(source, selection) {
  const forward = selection.anchor <= selection.head;
  const bounds = selectedLineBounds(source, selection);
  const block = source.slice(bounds.start, bounds.end);
  const fenced = block.match(/^```[^\n]*\n([\s\S]*)\n```$/u);
  if (fenced) {
    const inner = fenced[1];
    const openingLength = block.indexOf("\n") + 1;
    const next = source.slice(0, bounds.start) + inner + source.slice(bounds.end);
    const from = clamp(Math.min(selection.anchor, selection.head) - openingLength, 0, inner.length)
      + bounds.start;
    const to = clamp(Math.max(selection.anchor, selection.head) - openingLength, 0, inner.length)
      + bounds.start;
    return changed(next, orientedSelection(forward, from, to));
  }

  if (selection.anchor === selection.head && block.trim().length === 0) {
    const insertion = "```\n\n```";
    const next = source.slice(0, bounds.start) + insertion + source.slice(bounds.end);
    const cursor = bounds.start + 4;
    return changed(next, { anchor: cursor, head: cursor });
  }

  const opening = "```\n";
  const closing = "\n```";
  const next = source.slice(0, bounds.start) + opening + block + closing + source.slice(bounds.end);
  const from = Math.min(selection.anchor, selection.head) + opening.length;
  const to = Math.max(selection.anchor, selection.head) + opening.length;
  return changed(next, orientedSelection(forward, from, to));
}

function formatLines(source, selection, command) {
  const bounds = selectedLineBounds(source, selection);
  const lines = source.slice(bounds.start, bounds.end).split("\n");
  const activeLines = lines.filter((line) => line.trim().length > 0);
  const removesTarget = activeLines.length > 0 && activeLines.every((line) => lineHasTarget(line, command));
  let ordinal = 1;
  const transformations = lines.map((line) => {
    const transformed = transformLine(line, command, removesTarget, ordinal);
    if (line.trim().length > 0) ordinal += 1;
    return transformed;
  });
  const nextBlock = transformations.map((item) => item.text).join("\n");
  const next = source.slice(0, bounds.start) + nextBlock + source.slice(bounds.end);
  const map = (position) => bounds.start + mapBlockOffset(
    source.slice(bounds.start, bounds.end),
    transformations,
    clamp(position - bounds.start, 0, bounds.end - bounds.start),
  );
  return changed(next, {
    anchor: map(selection.anchor),
    head: map(selection.head),
  });
}

function transformLine(line, command, removesTarget, ordinal) {
  const indent = line.match(/^ {0,3}/u)?.[0] ?? "";
  const body = line.slice(indent.length);
  const heading = body.match(/^#{1,6}[ \t]+/u)?.[0] ?? "";
  const quote = body.match(/^>[ \t]?/u)?.[0] ?? "";
  const list = listPrefix(body);
  let removed = "";
  let inserted = "";

  if (command === "paragraph" || command.startsWith("heading-")) {
    removed = heading;
    inserted = command === "paragraph" ? "" : `${"#".repeat(Number(command.at(-1)))} `;
  } else if (command === "blockquote") {
    removed = quote;
    inserted = removesTarget ? "" : (quote || "> ");
  } else {
    removed = list;
    if (!removesTarget) {
      inserted = switchListPrefix(command, ordinal);
    }
  }

  const text = indent + inserted + body.slice(removed.length);
  return {
    text,
    oldPrefixLength: indent.length + removed.length,
    newPrefixLength: indent.length + inserted.length,
  };
}

function lineHasTarget(line, command) {
  const body = line.replace(/^ {0,3}/u, "");
  switch (command) {
    case "paragraph": return !/^#{1,6}[ \t]+/u.test(body);
    case "heading-1": return /^#[ \t]+/u.test(body);
    case "heading-2": return /^##[ \t]+/u.test(body);
    case "heading-3": return /^###[ \t]+/u.test(body);
    case "blockquote": return /^>[ \t]?/u.test(body);
    case "unordered-list": return /^[-+*][ \t]+(?!\[[ xX]\][ \t]+)/u.test(body);
    case "ordered-list": return /^\d+[.)][ \t]+/u.test(body);
    case "task-list": return /^[-+*][ \t]+\[[ xX]\][ \t]+/u.test(body);
    default: return false;
  }
}

function listPrefix(body) {
  return body.match(/^[-+*][ \t]+\[[ xX]\][ \t]+/u)?.[0]
    ?? body.match(/^\d+[.)][ \t]+/u)?.[0]
    ?? body.match(/^[-+*][ \t]+/u)?.[0]
    ?? "";
}

function switchListPrefix(command, ordinal) {
  switch (command) {
    case "unordered-list": return "- ";
    case "ordered-list": return `${ordinal}. `;
    case "task-list": return "- [ ] ";
    default: return "";
  }
}

function selectedLineBounds(source, selection) {
  const from = Math.min(selection.anchor, selection.head);
  const to = Math.max(selection.anchor, selection.head);
  const start = source.lastIndexOf("\n", Math.max(0, from - 1)) + 1;
  const effectiveEnd = to > from && source[to - 1] === "\n" ? to - 1 : to;
  const nextBreak = source.indexOf("\n", effectiveEnd);
  return {
    start,
    end: nextBreak < 0 ? source.length : nextBreak,
  };
}

function mapBlockOffset(originalBlock, transformations, offset) {
  const originalLines = originalBlock.split("\n");
  let oldStart = 0;
  let newStart = 0;
  for (let index = 0; index < originalLines.length; index += 1) {
    const oldLine = originalLines[index];
    const item = transformations[index];
    const oldEnd = oldStart + oldLine.length;
    if (offset <= oldEnd || index === originalLines.length - 1) {
      const column = clamp(offset - oldStart, 0, oldLine.length);
      const mappedColumn = column <= item.oldPrefixLength
        ? item.newPrefixLength
        : column + item.newPrefixLength - item.oldPrefixLength;
      return newStart + clamp(mappedColumn, 0, item.text.length);
    }
    oldStart = oldEnd + 1;
    newStart += item.text.length + 1;
  }
  return newStart;
}

function validSelection(selection, sourceLength) {
  return selection
    && Number.isSafeInteger(selection.anchor)
    && Number.isSafeInteger(selection.head)
    && selection.anchor >= 0
    && selection.head >= 0
    && selection.anchor <= sourceLength
    && selection.head <= sourceLength;
}

function orientedSelection(forward, from, to) {
  return forward ? { anchor: from, head: to } : { anchor: to, head: from };
}

function changed(source, selection) {
  return { applied: true, source, selection };
}

function unchanged(source, selection) {
  return { applied: false, source, selection };
}

function clamp(value, minimum, maximum) {
  return Math.max(minimum, Math.min(maximum, value));
}

function extensionMethods(type) {
  const descriptors = Object.getOwnPropertyDescriptors(type.prototype);
  delete descriptors.constructor;
  return descriptors;
}
