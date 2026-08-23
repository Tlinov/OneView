import {
  analysisResult,
  diagnostic,
  incompatible,
  publicToken,
  skipSpace,
} from "./MermaidRenderSupport.js";
import {
  consumeClassLine,
  consumeERLine,
  consumeSequenceLine,
  consumeStateLine,
  consumeXYLine,
} from "./MermaidCompatibilityDialects.js";

export function analyzeCompatibility(source) {
  const tokens = tokenize(source);
  const content = tokens.filter((token) => token.kind === "content");
  const consumedTokens = tokens.filter((token) => token.kind === "comment");
  const diagnostics = tokens
    .filter((token) => token.kind === "directive")
    .map((token) => diagnostic(
      "unsupported_directive",
      `Mermaid directive on line ${token.line} requires official Mermaid`,
      token.line,
      token.column
    ));
  if (content.length === 0) {
    diagnostics.push(diagnostic("empty_source", "The Mermaid block is empty", 1));
    return analysisResult("unknown", false, tokens, consumedTokens, diagnostics);
  }

  const header = content[0];
  const headerType = detectHeader(header.text);
  if (!headerType.supported) {
    diagnostics.push(diagnostic(
      "unsupported_diagram_type",
      `Diagram type “${headerType.type}” requires official Mermaid`,
      header.line
    ));
    return {
      diagramType: headerType.type,
      supported: false,
      fullyConsumed: false,
      tokenCount: tokens.length,
      consumedTokens: consumedTokens.map(publicToken),
      diagnostics,
    };
  }

  consumedTokens.push(header);
  const body = content.slice(1);
  const state = {
    stack: [],
    namespaceOpen: false,
    classBody: false,
    entityBody: false,
    stateReferences: new Set(),
    stateAliases: new Set(),
    flowNodes: new Map(),
    sequenceActors: new Map(),
  };
  for (const token of body) {
    const consumption = consumeLine(headerType.type, token.text, state);
    const kind = typeof consumption === "string" ? consumption : null;
    if (kind) {
      consumedTokens.push({ ...token, syntax: kind });
    } else {
      const issue = consumption?.diagnostic;
      diagnostics.push(diagnostic(
        issue?.code || "unconsumed_syntax",
        issue?.message || `Beautiful Mermaid does not fully consume line ${token.line}; using official Mermaid`,
        token.line,
        token.column
      ));
    }
  }

  if (state.stack.length > 0 || state.namespaceOpen || state.classBody || state.entityBody) {
    diagnostics.push(diagnostic(
      "unclosed_construct",
      "Beautiful Mermaid input contains an unclosed block; using official Mermaid",
      content[content.length - 1].line
    ));
  }
  const fullyConsumed = diagnostics.length === 0 && consumedTokens.length === tokens.filter((t) => t.kind !== "blank").length;
  return {
    diagramType: headerType.type,
    supported: true,
    fullyConsumed,
    tokenCount: tokens.length,
    consumedTokens: consumedTokens.sort((a, b) => a.index - b.index).map(publicToken),
    diagnostics,
  };
}

function tokenize(source) {
  const lines = String(source).replace(/\r\n?/g, "\n").split("\n");
  let offset = 0;
  return lines.map((raw, index) => {
    const leading = raw.match(/^\s*/)[0].length;
    const text = raw.trim();
    const kind = text.length === 0
      ? "blank"
      : text.startsWith("%%{")
        ? "directive"
        : text.startsWith("%%")
          ? "comment"
          : "content";
    const token = {
      index,
      line: index + 1,
      column: leading + 1,
      start: offset + leading,
      end: offset + raw.length,
      text,
      kind,
    };
    offset += raw.length + 1;
    return token;
  });
}

function detectHeader(header) {
  if (/^(?:graph|flowchart)\s+(?:TD|TB|LR|BT|RL)$/i.test(header)) return { type: "flowchart", supported: true };
  if (/^stateDiagram(?:-v2)?$/i.test(header)) return { type: "state", supported: true };
  if (/^sequenceDiagram$/i.test(header)) return { type: "sequence", supported: true };
  if (/^classDiagram$/i.test(header)) return { type: "class", supported: true };
  if (/^erDiagram$/i.test(header)) return { type: "er", supported: true };
  if (/^xychart(?:-beta)?(?:\s+horizontal)?$/i.test(header)) return { type: "xychart", supported: true };
  return { type: header.split(/[\s;]/, 1)[0] || "unknown", supported: false };
}

function consumeLine(type, line, state) {
  const metadata = consumeAccessibilityMetadata(line);
  if (metadata) return metadata;
  switch (type) {
    case "flowchart": return consumeFlowchartLine(line, state);
    case "state": return consumeStateLine(line, state);
    case "sequence": return consumeSequenceLine(line, state);
    case "class": return consumeClassLine(line, state);
    case "er": return consumeERLine(line, state);
    case "xychart": return consumeXYLine(line);
    default: return null;
  }
}

function consumeAccessibilityMetadata(line) {
  if (!/^acc(?:Title|Descr)(?:\s*:|\s*\{)/.test(line)) return null;
  return incompatible(
    "unsupported_accessibility_metadata",
    "Mermaid accessibility metadata requires official Mermaid"
  );
}

function consumeFlowchartLine(line, state) {
  if (/^direction\s+(?:TD|TB|LR|BT|RL)$/i.test(line) && state.stack.length > 0) return "direction";
  if (/^subgraph\s+.+$/.test(line)) {
    state.stack.push("subgraph");
    return "subgraph_start";
  }
  if (line === "end" && state.stack.at(-1) === "subgraph") {
    state.stack.pop();
    return "subgraph_end";
  }
  if (line === "end") {
    return incompatible(
      "unconsumed_syntax",
      "Flowchart end does not close an open subgraph; using official Mermaid"
    );
  }
  return consumeFlowNodeLine(line, state);
}

function consumeFlowNodeLine(line, state) {
  let group = consumeNodeGroup(line, 0);
  if (!group) return null;
  const nodes = [...group.nodes];
  let cursor = skipSpace(line, group.cursor);
  if (cursor === line.length) return consumeFlowNodeSemantics(nodes, state);
  let edgeCount = 0;
  while (cursor < line.length) {
    cursor = consumeArrow(line, cursor);
    if (cursor < 0) return null;
    group = consumeNodeGroup(line, cursor);
    if (!group) return null;
    nodes.push(...group.nodes);
    cursor = skipSpace(line, group.cursor);
    edgeCount += 1;
  }
  return edgeCount > 0 ? consumeFlowNodeSemantics(nodes, state) : null;
}

function consumeNodeGroup(line, start) {
  let node = consumeNode(line, start);
  if (!node) return null;
  const nodes = [node];
  let cursor = node.cursor;
  while (true) {
    cursor = skipSpace(line, cursor);
    if (line[cursor] !== "&") return { cursor, nodes };
    node = consumeNode(line, skipSpace(line, cursor + 1));
    if (!node) return null;
    nodes.push(node);
    cursor = node.cursor;
  }
}

function consumeNode(line, start) {
  let cursor = skipSpace(line, start);
  const nodeStart = cursor;
  const id = line.slice(cursor).match(/^[A-Za-z0-9_-]+/);
  if (!id) return null;
  cursor += id[0].length;
  const pairs = [
    ["(((", ")))"], ["([", "])"], ["((", "))"], ["[[", "]]"], ["[(", ")]"],
    ["[/", "\\]"], ["[\\", "/]"], [">", "]"], ["{{", "}}"], ["[", "]"], ["(", ")"], ["{", "}"],
  ];
  let explicit = false;
  for (const [open, close] of pairs) {
    if (!line.startsWith(open, cursor)) continue;
    const closeAt = line.indexOf(close, cursor + open.length);
    if (closeAt < 0) return null;
    cursor = closeAt + close.length;
    explicit = true;
    break;
  }
  return {
    cursor,
    id: id[0],
    explicit,
    definition: explicit ? line.slice(nodeStart, cursor) : null,
  };
}

function consumeFlowNodeSemantics(nodes, state) {
  for (const node of nodes) {
    const hasPriorDefinition = state.flowNodes.has(node.id);
    const priorDefinition = state.flowNodes.get(node.id);
    if (
      node.explicit &&
      hasPriorDefinition &&
      (priorDefinition === null || priorDefinition !== node.definition)
    ) {
      return incompatible(
        "semantic_node_redefinition",
        `Node “${node.id}” is defined after Beautiful Mermaid already created it; using official Mermaid`
      );
    }
    if (!hasPriorDefinition) state.flowNodes.set(node.id, node.definition);
  }
  return "node_or_edge";
}

function consumeArrow(line, start) {
  let cursor = skipSpace(line, start);
  const direct = line.slice(cursor).match(/^(?:<)?(?:-->|-\.->|==>|---|-\.-|===)/);
  if (direct) {
    cursor += direct[0].length;
    if (line[cursor] === "|") {
      const close = line.indexOf("|", cursor + 1);
      if (close < 0) return -1;
      cursor = close + 1;
    }
    return skipSpace(line, cursor);
  }
  const embedded = line.slice(cursor).match(/^(?:<)?(?:--|-\.|==)\s+.+?\s+(?:-->|---|\.->|-\.-|==>|===)/);
  return embedded ? skipSpace(line, cursor + embedded[0].length) : -1;
}
