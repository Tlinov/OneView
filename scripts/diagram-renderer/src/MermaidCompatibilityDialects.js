import { incompatible } from "./MermaidRenderSupport.js";

export function consumeStateLine(line, state) {
  if (/^direction\s+(?:TD|TB|LR|BT|RL)$/i.test(line)) return "direction";
  const group = line.match(/^state\s+(?:"[^"]+"\s+as\s+)?([\w\p{L}]+)\s*\{$/u);
  if (group) {
    const hasAlias = /^state\s+"/.test(line);
    if (hasAlias && !consumeStateAlias(group[1], state)) return null;
    state.stack.push("state");
    return "state_start";
  }
  if (line === "}" && state.stack.at(-1) === "state") {
    state.stack.pop();
    return "state_end";
  }
  const alias = line.match(/^state\s+"[^"]+"\s+as\s+([\w\p{L}]+)$/u);
  if (alias) return consumeStateAlias(alias[1], state) ? "state_alias" : null;
  const transition = line.match(/^(\[\*\]|[\w\p{L}-]+)\s*-->\s*(\[\*\]|[\w\p{L}-]+)(?:\s*:\s*.+)?$/u);
  if (transition) {
    for (const identifier of transition.slice(1)) {
      if (identifier !== "[*]") state.stateReferences.add(identifier);
    }
    return "transition";
  }
  return null;
}

function consumeStateAlias(identifier, state) {
  if (state.stateReferences.has(identifier) || state.stateAliases.has(identifier)) return false;
  state.stateAliases.add(identifier);
  return true;
}

export function consumeSequenceLine(line, state) {
  const actor = line.match(/^(?:participant|actor)\s+(\S+?)(?:\s+as\s+.+)?$/);
  if (actor) {
    const existing = state.sequenceActors.get(actor[1]);
    if (existing && !(existing.origin === "declared" && existing.signature === line)) {
      return incompatible(
        "semantic_late_actor_declaration",
        `Actor “${actor[1]}” is declared after Beautiful Mermaid already created it; using official Mermaid`
      );
    }
    state.sequenceActors.set(actor[1], { origin: "declared", signature: line });
    return "actor";
  }
  const note = line.match(/^Note\s+(?:left of|right of|over)\s+([^:]+):\s*.+$/i);
  if (note) {
    for (const identifier of note[1].split(",").map((item) => item.trim()).filter(Boolean)) {
      consumeSequenceActorReference(identifier, state);
    }
    return "note";
  }
  const block = line.match(/^(loop|alt|opt|par|critical|break)(?:\s+.*)?$/);
  if (block) {
    state.stack.push("sequence");
    return "block_start";
  }
  if (/^(?:else|and)(?:\s+.*)?$/.test(line) && state.stack.at(-1) === "sequence") return "block_divider";
  if (line === "end" && state.stack.at(-1) === "sequence") {
    state.stack.pop();
    return "block_end";
  }
  const message = line.match(/^(\S+?)\s*(?:->>|-->>|-\)|--\)|-x|--x|->|-->)\s*[+-]?(\S+?)\s*:\s*.+$/);
  if (message) {
    consumeSequenceActorReference(message[1], state);
    consumeSequenceActorReference(message[2], state);
    return "message";
  }
  return null;
}

function consumeSequenceActorReference(identifier, state) {
  if (!state.sequenceActors.has(identifier)) {
    state.sequenceActors.set(identifier, { origin: "inferred", signature: null });
  }
}

export function consumeClassLine(line, state) {
  if (state.classBody) {
    if (line === "}") {
      state.classBody = false;
      return "class_end";
    }
    return fullyConsumesClassMember(line) ? "class_member" : null;
  }
  const namespace = line.match(/^namespace\s+(\S+)\s*\{$/);
  if (namespace && !isPlainClassIdentifier(namespace[1])) {
    return incompatibleClassIdentifier(namespace[1]);
  }
  if (namespace && !state.namespaceOpen) {
    state.namespaceOpen = true;
    return "namespace_start";
  }
  if (line === "}" && state.namespaceOpen) {
    state.namespaceOpen = false;
    return "namespace_end";
  }
  const classBlock = line.match(/^class\s+(\S+?)(?:\s*~\w+~)?\s*\{$/);
  if (classBlock && !isPlainClassIdentifier(classBlock[1])) {
    return incompatibleClassIdentifier(classBlock[1]);
  }
  if (classBlock) {
    state.classBody = true;
    return "class_start";
  }
  const annotation = line.match(/^class\s+(\S+?)\s*\{\s*<<\w+>>\s*\}$/);
  if (annotation && !isPlainClassIdentifier(annotation[1])) {
    return incompatibleClassIdentifier(annotation[1]);
  }
  if (annotation) return "class_annotation";
  const declaration = line.match(/^class\s+(\S+?)(?:\s*~\w+~)?$/);
  if (declaration && !isPlainClassIdentifier(declaration[1])) {
    return incompatibleClassIdentifier(declaration[1]);
  }
  if (declaration) return "class";
  const relationship = consumeClassRelationship(line);
  if (relationship) return relationship;
  const inlineMember = line.match(/^(\S+?)\s*:\s*(.+)$/);
  if (inlineMember && fullyConsumesClassMember(inlineMember[2])) {
    return isPlainClassIdentifier(inlineMember[1])
      ? "class_member_inline"
      : incompatibleClassIdentifier(inlineMember[1]);
  }
  return null;
}

function isPlainClassIdentifier(identifier) {
  return /^[\p{L}_][\p{L}\p{N}_-]*$/u.test(identifier);
}

function incompatibleClassIdentifier(identifier) {
  return incompatible(
    "semantic_class_display_label",
    `Class identifier “${identifier}” carries syntax Beautiful Mermaid renders as literal text; using official Mermaid`
  );
}

export function consumeERLine(line, state) {
  if (state.entityBody) {
    if (line === "}") {
      state.entityBody = false;
      return "entity_end";
    }
    return fullyConsumesERAttribute(line) ? "attribute" : null;
  }
  if (/^\S+\s*\{$/.test(line)) {
    state.entityBody = true;
    return "entity_start";
  }
  if (fullyConsumesERRelationship(line)) return "relationship";
  return null;
}

function fullyConsumesClassMember(line) {
  if (/^<<\w+>>$/.test(line)) return true;
  const member = line.trim().replace(/;$/, "");
  if (member.length === 0) return false;
  if (/^[+\-#~]?[\w\p{L}.$*<>-]+\([^)]*\)(?:\s+\S.*)?$/u.test(member)) return true;
  return /^[+\-#~]?(?:[\w\p{L}.$*<>-]+\s+)?[\w\p{L}.$*<>-]+$/u.test(member);
}

function consumeClassRelationship(line) {
  const relationship = line.match(/^(\S+?)\s+(?:"[^"]*"\s+)?(?:<\|--|<\|\.\.|\*--|o--|-->|--\*|--o|--\|>|\.\.>|\.\.\|>|<--|<\.\.|--)\s+(?:"[^"]*"\s+)?(\S+?)(?:\s*:\s*.+)?$/);
  if (!relationship) return null;
  const incompatibleIdentifier = relationship.slice(1).find((identifier) => !isPlainClassIdentifier(identifier));
  return incompatibleIdentifier
    ? incompatibleClassIdentifier(incompatibleIdentifier)
    : "relationship";
}

function fullyConsumesERAttribute(line) {
  const match = line.match(/^\S+\s+\S+(?:\s+(.+))?$/);
  if (!match) return false;
  if (!match[1]) return true;
  const rest = match[1].trim();
  const comment = rest.match(/(?:^|\s)"[^"]*"$/);
  const constraints = (comment ? rest.slice(0, comment.index).trim() : rest).split(/\s+/).filter(Boolean);
  const quoteCount = (rest.match(/"/g) || []).length;
  if (quoteCount !== (comment ? 2 : 0)) return false;
  return constraints.every((item) => /^(?:PK|FK|UK)$/i.test(item));
}

function fullyConsumesERRelationship(line) {
  const cardinality = "(?:\\|\\||o\\||\\|o|\\}\\||\\|\\{|o\\{|\\{o)";
  return new RegExp(`^\\S+\\s+${cardinality}(?:--|\\.\\.)${cardinality}\\s+\\S+\\s*:\\s*.+$`).test(line);
}

export function consumeXYLine(line) {
  if (/^title\s+"[^"]+"$/.test(line)) return "title";
  const categories = line.match(/^x-axis\s+(?:"[^"]*"\s*)?\[([^\]]+)\]$/);
  if (categories) {
    const items = parseXYCategories(categories[1]);
    if (!items) return null;
    if (items.some((item) => item.quoted)) {
      return incompatible(
        "semantic_quoted_xy_category",
        "Beautiful Mermaid preserves Mermaid category quotes as visible text; using official Mermaid"
      );
    }
    return "x_categories";
  }
  if (/^[xy]-axis\s+(?:"[^"]*"\s+)?-?\d+(?:\.\d+)?\s*-->\s*-?\d+(?:\.\d+)?$/.test(line)) return "axis_range";
  if (/^y-axis\s+"[^"]+"$/.test(line)) return "axis_title";
  const series = line.match(/^(?:bar|line)\s+\[([^\]]+)\]$/);
  if (series && series[1].split(",").every((value) => Number.isFinite(Number(value.trim())))) return "series";
  return null;
}

function parseXYCategories(source) {
  const items = [];
  let start = 0;
  let quoted = false;
  for (let index = 0; index <= source.length; index += 1) {
    const character = source[index];
    if (character === '"' && source[index - 1] !== "\\") quoted = !quoted;
    if (index < source.length && (character !== "," || quoted)) continue;
    if (quoted) return null;
    const value = source.slice(start, index).trim();
    if (!value) return null;
    items.push({ value, quoted: value.startsWith('"') && value.endsWith('"') });
    start = index + 1;
  }
  return items.length > 0 ? items : null;
}
