import { Decoration, ViewPlugin } from "@codemirror/view";

function headingClass(doc, number) {
  const text = doc.line(number).text;
  const title = text.trim();
  if (!title || text !== title || title.length > 72 || /[.!?;:,]$/u.test(title)) return null;
  const hasCase = /\p{L}/u.test(title) && title.toLocaleUpperCase() !== title.toLocaleLowerCase();
  const capitals = hasCase && title === title.toLocaleUpperCase();
  if (number === 1 && capitals) return "oneview-heading oneview-heading-1";
  if (/^\d+(?:\.\d+)*[.)]\s/u.test(title) && capitals) return "oneview-heading oneview-heading-2";
  const isolated = number > 1 && number + 1 < doc.lines
    && !doc.line(number - 1).text.trim() && !doc.line(number + 1).text.trim();
  if (isolated && /^\p{Lu}/u.test(title) && title.split(/\s+/u).length <= 6) return "oneview-heading oneview-heading-3";
  return null;
}

function decorate(view) {
  const lines = new Set();
  for (const range of view.visibleRanges) {
    for (let n = view.state.doc.lineAt(range.from).number; n <= view.state.doc.lineAt(range.to).number; ++n) lines.add(n);
  }
  const marks = [];
  for (const n of lines) {
    const style = headingClass(view.state.doc, n);
    if (style) marks.push(Decoration.line({ class: style }).range(view.state.doc.line(n).from));
  }
  return Decoration.set(marks, true);
}

export const proseHeadings = ViewPlugin.fromClass(class {
  constructor(view) { this.decorations = decorate(view); }
  update(update) {
    if (update.docChanged || update.viewportChanged) this.decorations = decorate(update.view);
  }
}, { decorations: value => value.decorations });
