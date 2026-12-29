import { syntaxTree } from "@codemirror/language";
import { EditorSelection, Prec, StateField } from "@codemirror/state";
import { BlockWrapper, Decoration, EditorView, keymap, WidgetType } from "@codemirror/view";
import { previewMarkers } from "./TextDocumentPreviewIndex.js";
import { activeSourceBlocks } from "./TextDocumentSourceBlocks.js";

function cellsOf(row) {
  const separators = row.getChildren("TableDelimiter");
  const cells = [];
  let from = row.from;
  for (const bar of separators) {
    if (bar.from > from || bar.from !== row.from) cells.push({ from, to: bar.from });
    from = bar.to;
  }
  if (from < row.to) cells.push({ from, to: row.to });
  return cells;
}

class EmptyCell extends WidgetType {
  constructor(position, column) { super(); this.position = position; this.column = column; }
  eq(other) { return this.position === other.position && this.column === other.column; }
  toDOM(view) {
    const cell = document.createElement("span");
    cell.className = "oneview-table-cell";
    cell.style.gridColumn = String(this.column);
    cell.setAttribute("role", "cell");
    cell.onclick = () => { view.dispatch({ selection: EditorSelection.cursor(this.position) }); view.focus(); };
    return cell;
  }
}

// A GFM table always has a delimiter row containing both "-" and "|".
// Let the syntax tree decide whether this candidate belongs to a table,
// including inside quotes or lists, without walking unrelated paragraphs.
function* indexedTables(state) {
  const tree = syntaxTree(state), candidates = state.field(previewMarkers).tables;
  let previousEnd = 0;
  for (let it = candidates.iter(); it.value; it.next()) {
    if (it.from < previousEnd) continue;
    const pipe = it.from + state.doc.sliceString(it.from, it.to).indexOf("|");
    let node = tree.resolve(pipe, 1);
    while (node && node.name !== "Table") node = node.parent;
    if (node) {
      previousEnd = node.to;
      yield node;
    }
  }
}

function tableLayout(state) {
  const wrappers = [], marks = [], structure = [];
  for (const table of indexedTables(state)) {
    const header = table.getChild("TableHeader");
    if (!header) continue;
    const columns = cellsOf(header).length;
    if (!columns) continue;
    const delimiter = table.getChild("TableDelimiter");
    const alignments = delimiter ? state.sliceDoc(delimiter.from, delimiter.to).trim()
      .replace(/^\||\|$/gu, "").split("|").map(token => {
        const value = token.trim();
        return value.endsWith(":") ? (value.startsWith(":") ? "center" : "right") : "left";
      }) : [];
    // CodeMirror measures the lines inside a wrapper. Keep all vertical spacing
    // on those lines so hit testing below the table uses the same coordinates.
    wrappers.push(BlockWrapper.create({ tagName: "div", attributes: {
      class: "oneview-table-widget", role: "table", style: `--oneview-columns:${columns}`,
    }}).range(state.doc.lineAt(table.from).from, table.to));
    if (delimiter) {
      structure.push(Decoration.line({ class: "oneview-table-divider", attributes: { "aria-hidden": "true" } }).range(state.doc.lineAt(delimiter.from).from));
    }
    for (const row of [header, ...table.getChildren("TableRow")]) {
      const isHeader = row === header;
      structure.push(Decoration.line({ class: "oneview-table-row" + (isHeader ? " is-header" : ""), attributes: { role: "row" } }).range(state.doc.lineAt(row.from).from));
      for (const bar of row.getChildren("TableDelimiter")) {
        structure.push(Decoration.mark({ class: "oneview-table-delimiter", attributes: { "aria-hidden": "true" } }).range(bar.from, bar.to));
      }
      cellsOf(row).forEach((cell, index) => {
        if (cell.from === cell.to) {
          structure.push(Decoration.widget({ widget: new EmptyCell(cell.from, index + 1) }).range(cell.from));
        } else {
          marks.push(Decoration.mark({ class: "oneview-table-cell", attributes: {
            role: isHeader ? "columnheader" : "cell",
            style: `grid-column:${index + 1};text-align:${alignments[index] || "left"}`,
          }}).range(cell.from, cell.to));
        }
      });
    }
  }
  return { wraps: BlockWrapper.set(wrappers, true), cells: Decoration.set(marks, true), structure: Decoration.set(structure, true) };
}

function moveCell(view, direction) {
  const pos = view.state.selection.main.head;
  let node = syntaxTree(view.state).resolveInner(pos, -1);
  while (node && node.name !== "Table") node = node.parent;
  if (!node) return false;
  const cells = [node.getChild("TableHeader"), ...node.getChildren("TableRow")].filter(Boolean).flatMap(cellsOf);
  const index = cells.findIndex(cell => pos >= cell.from && pos <= cell.to);
  const next = cells[index + direction];
  if (index < 0 || !next) return false;
  const padding = view.state.sliceDoc(next.from, next.to).match(/^\s*/u)[0].length;
  view.dispatch({ selection: EditorSelection.cursor(next.from + padding), scrollIntoView: true });
  return true;
}

const tables = StateField.define({
  create: tableLayout,
  update(layout, tr) {
    return tr.docChanged || syntaxTree(tr.state) !== syntaxTree(tr.startState) ? tableLayout(tr.state) : layout;
  },
});

function visibleTables(state) {
  const layout = state.field(tables);
  let { wraps, cells, structure } = layout;
  for (const block of state.field(activeSourceBlocks)) {
    layout.wraps.between(block.from, block.to, (from, to) => {
      if (from < block.from || to > block.to) return;
      const hide = { filterFrom: from, filterTo: to, filter: (a, b) => a < from || b > to };
      wraps = wraps.update(hide);
      cells = cells.update(hide);
      structure = structure.update(hide);
    });
  }
  return wraps === layout.wraps ? layout : { wraps, cells, structure };
}

const displayed = StateField.define({
  create: visibleTables,
  update(value, tr) {
    if (tr.startState.field(tables, false) === tr.state.field(tables)
        && tr.startState.field(activeSourceBlocks, false) === tr.state.field(activeSourceBlocks)) return value;
    return visibleTables(tr.state);
  },
  provide: field => [
    EditorView.blockWrappers.from(field, x => x.wraps),
    EditorView.outerDecorations.from(field, x => x.cells),
    EditorView.decorations.from(field, x => x.structure),
  ],
});

export const tableEditing = [
  previewMarkers, tables, displayed,
  Prec.high(keymap.of([
    { key: "Tab", run: view => moveCell(view, 1) },
    { key: "Shift-Tab", run: view => moveCell(view, -1) },
  ])),
];
