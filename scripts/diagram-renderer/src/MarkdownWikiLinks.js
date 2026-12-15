import { tags } from "@lezer/highlight";

export const wikiLinks = {
  defineNodes: [{ name: "WikiLink", style: tags.link }],
  parseInline: [{
    name: "WikiLink", before: "Link",
    parse(cx, next, pos) {
      if (next !== 91 || cx.char(pos + 1) !== 91) return -1;
      for (let end = pos + 2; end + 1 < cx.end; end++) {
        if (cx.char(end) === 10 || cx.char(end) === 91) return -1;
        if (cx.char(end) === 93 && cx.char(end + 1) === 93 && end > pos + 2) {
          return cx.addElement(cx.elt("WikiLink", pos, end + 2));
        }
      }
      return -1;
    },
  }],
};
