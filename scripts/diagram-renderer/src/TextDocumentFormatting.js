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

export function applyFormatting(editor, command, documentID) {
  if (!editor.context || editor.context.documentID !== documentID) {
    return { status: "stale", applied: false };
  }
  if (!editor.isEditable || !editor.isMarkdown && !(editor.displayMode === "source" && editor.profile.kind === "markdown")) {
    return { status: "unavailable", applied: false };
  }

  const formatted = markdownFormattingTransaction(editor.view.state, command);
  if (!formatted) return { status: "unsupported", applied: false };

  editor.view.dispatch({
    changes: formatted.changes,
    selection: EditorSelection.range(
      formatted.selection.anchor,
      formatted.selection.head,
    ),
    scrollIntoView: true,
  });
  editor.view.focus();
  return {
    status: "applied",
    applied: true,
    selection: formatted.selection,
  };
}

// A line break in the editor is one logical character. Replacing the whole
// selection would lose the file's individual CR, LF and CRLF separators.
export function markdownFormattingTransaction(state, command) {
  const { doc } = state, selection = state.selection.main;
  const markers = inlineMarkers[command];
  if (markers) return formatInline(doc, selection, ...markers);
  const first = doc.lineAt(selection.from);
  const last = doc.lineAt(selection.to > selection.from ? selection.to - 1 : selection.to);
  if (command === "code-block") return formatCodeBlock(state, first, last, selection);
  if (lineCommands.has(command)) return formatLines(state, first, last, selection, command);
  return null;
}

function formatInline(doc, { from, to, anchor, head }, open, close) {
  const forward = anchor <= head;
  if (hasMatchingOuterMarkers(doc, from, to, open, close)) {
    return {
      changes: [{ from: from - open.length, to: from }, { from: to, to: to + close.length }],
      selection: orientedSelection(forward, from - open.length, to - open.length),
    };
  }
  if (to - from >= open.length + close.length
      && doc.sliceString(from, from + open.length) === open
      && doc.sliceString(to - close.length, to) === close) {
    return {
      changes: [{ from, to: from + open.length }, { from: to - close.length, to }],
      selection: orientedSelection(forward, from, to - open.length - close.length),
    };
  }
  return {
    changes: [{ from, insert: open }, { from: to, insert: close }],
    selection: orientedSelection(forward, from + open.length, to + open.length),
  };
}

function hasMatchingOuterMarkers(doc, from, to, open, close) {
  if (from < open.length || to + close.length > doc.length
      || doc.sliceString(from - open.length, from) !== open
      || doc.sliceString(to, to + close.length) !== close) return false;
  if (open !== "*") return true;
  // A pair of asterisks on either side belongs to bold, not italic.
  const left = doc.sliceString(Math.max(0, from - 3), from);
  const right = doc.sliceString(to, Math.min(doc.length, to + 3));
  return !/(?:^|[^*])\*\*$/u.test(left) && !/^\*\*(?:[^*]|$)/u.test(right);
}

function formatCodeBlock(state, first, last, { anchor, head }) {
  const from = first.from, to = last.to;
  if (last.number >= first.number + 2 && first.text.startsWith("```") && last.text === "```") {
    const start = first.to + 1, end = last.from - 1;
    const map = position => from + Math.max(0, Math.min(end, position) - start);
    return {
      changes: [{ from, to: start }, { from: end, to }],
      selection: { anchor: map(anchor), head: map(head) },
    };
  }
  const opening = "```" + state.lineBreak, closing = state.lineBreak + "```";
  if (anchor === head && !first.text.trim()) {
    return {
      changes: { from, to, insert: opening + closing },
      selection: { anchor: from + 4, head: from + 4 },
    };
  }
  return {
    changes: [{ from, insert: opening }, { from: to, insert: closing }],
    selection: { anchor: anchor + 4, head: head + 4 },
  };
}

function formatLines(state, first, last, { anchor, head }, command) {
  const lines = Array.from(state.doc.iterLines(first.number, last.number + 1));
  const active = lines.filter(line => line.trim().length);
  const remove = active.length > 0 && active.every(line => lineHasTarget(line, command));
  let ordinal = 1, offset = first.from;
  const edits = [];
  for (const line of lines) {
    const { indent, removed, inserted } = transformLine(line, command, remove, ordinal);
    if (removed !== inserted) {
      const from = offset + indent.length;
      edits.push({ from, to: from + removed.length, insert: inserted });
    }
    if (line.trim().length) ordinal++;
    offset += line.length + 1;
  }
  const changes = state.changes(edits);
  const map = pos => changes.mapPos(Math.min(pos, last.to), 1);
  return { changes, selection: { anchor: map(anchor), head: map(head) } };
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

  return { indent, removed, inserted };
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

function orientedSelection(forward, from, to) {
  return forward ? { anchor: from, head: to } : { anchor: to, head: from };
}
