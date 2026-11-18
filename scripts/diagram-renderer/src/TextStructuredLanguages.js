// Stream parsers share CodeMirror's incremental parsing with source code and
// with fenced blocks. A quoted CSV field can span multiple physical lines.
export function delimited(separator) {
  return {
    startState: () => ({ quoted: false, fieldStart: true }),
    token(stream, state) {
      if (stream.sol() && !state.quoted) state.fieldStart = true;
      if (!state.quoted && stream.eat(separator)) {
        state.fieldStart = true;
        return "separator";
      }
      if (!state.quoted && state.fieldStart) state.quoted = Boolean(stream.eat('"'));
      state.fieldStart = false;
      if (state.quoted) {
        while (!stream.eol()) {
          if (stream.next() === '"' && !stream.eat('"')) {
            state.quoted = false;
            break;
          }
        }
        return "string";
      }
      if (!stream.skipTo(separator)) stream.skipToEnd();
      return /^\s*[+-]?(?:\d+\.?\d*|\.\d+)(?:e[+-]?\d+)?\s*$/i.test(stream.current()) ? "number" : null;
    },
  };
}

export const log = {
  token(stream) {
    if (stream.eatSpace()) return null;
    if (stream.match(/^(?:\d{4}-\d{2}-\d{2}(?:[T ]\d{2}:\d{2}:\d{2})?|\d{2}:\d{2}:\d{2})(?:[.,]\d+)?(?:Z|[+-]\d{2}:?\d{2})?\b/)) return "number";
    if (stream.match(/^\w+/)) {
      switch (stream.current()) {
        case "ERROR": case "FATAL": case "CRITICAL": return "invalid";
        case "WARNING": case "WARN": return "atom";
        case "INFO": case "NOTICE": return "labelName";
        case "TRACE": case "DEBUG": return "comment";
        default: return stream.peek() === "=" ? "propertyName" : null;
      }
    }
    stream.next();
    return null;
  },
};

const mermaidKeyword = /^(?:flowchart|graph|sequenceDiagram|classDiagram|stateDiagram(?:-v2)?|erDiagram|journey|gantt|pie|mindmap|timeline|gitGraph|subgraph|end|direction|participant|actor|as|loop|alt|opt|par|critical|else|and|break|note|classDef|class|style|linkStyle|click|state|section|title|autonumber)\b/i;

export const mermaid = {
  token(stream) {
    if (stream.eatSpace()) return null;
    if (stream.match("%%")) { stream.skipToEnd(); return "comment"; }
    if (stream.match(/^"(?:[^"\\]|\\.)*"?/)) return "string";
    if (stream.match(mermaidKeyword)) return "keyword";
    if (stream.match(/^(?:TD|TB|BT|LR|RL)\b/)) return "atom";
    if (stream.match(/^(?:<\|[-.]+|[-.]+\|>|<?[-=.]+[>ox)]{0,2})/)) return "operator";
    if (!stream.eatWhile(/[\w\p{L}]/u)) stream.next();
    return null;
  },
};
