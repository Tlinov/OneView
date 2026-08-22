const compactOriginLength = 28;
const compactDestinationLength = 24;
const pathPrefixes = ["/", "~/", "./", "../"];
const pathNavigationURL = "oneview-reference://reveal";
const leadingBoundary = new Set(["(", "[", "{", "<", "\"", "'"]);
const trailingBoundary = new Set([")", "]", "}", ">", "\"", "'", ".", ",", ";", ":", "!", "?"]);

export function referencePresentation(source) {
  if (typeof source !== "string") return null;
  const authored = source.trim();
  if (!authored || /\s/u.test(authored)) return null;

  const urlPresentation = presentURL(authored);
  if (urlPresentation) return urlPresentation;
  if (!pathPrefixes.some((prefix) => authored.startsWith(prefix))) return null;

  const components = pathComponents(authored);
  if (components.length === 0) return null;
  return {
    kind: "path",
    label: presentDestination(components),
  };
}

export function compactReferenceLabel(source) {
  return referencePresentation(source)?.label ?? null;
}

export function referenceRanges(source) {
  const ranges = [];
  for (const match of source.matchAll(/\S+/gu)) {
    const token = match[0];
    let start = 0;
    let end = token.length;
    while (start < end && leadingBoundary.has(token[start])) start += 1;
    while (end > start && trailingBoundary.has(token[end - 1])) end -= 1;
    if (start === end) continue;

    const authored = token.slice(start, end);
    const presentation = referencePresentation(authored);
    if (!presentation || presentation.label === authored) continue;
    ranges.push({
      from: match.index + start,
      to: match.index + end,
      source: authored,
      ...presentation,
    });
  }
  return ranges;
}

export function compactRenderedReferences(root) {
  for (const anchor of root.querySelectorAll("a[href]")) {
    if (anchor.childElementCount > 0) continue;
    const authored = anchor.textContent?.trim() ?? "";
    const label = compactReferenceLabel(authored);
    if (!label || label === authored) continue;
    anchor.textContent = label;
    if (!anchor.hasAttribute("title")) anchor.title = anchor.getAttribute("href") ?? authored;
  }

  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  const textNodes = [];
  while (walker.nextNode()) {
    const text = walker.currentNode;
    if (!text.parentElement?.closest("a,code,pre,button,.oneview-diagram")) textNodes.push(text);
  }
  for (const text of textNodes) compactTextNodeReferences(text);
}

function presentURL(authored) {
  if (
    !authored.startsWith("www.")
    && !/^(?:https?|mailto|file):/iu.test(authored)
  ) return null;
  const candidate = authored.startsWith("www.") ? `https://${authored}` : authored;
  let url;
  try {
    url = new URL(candidate);
  } catch {
    return null;
  }

  if (url.protocol === "mailto:") {
    const address = safeDecode(url.pathname);
    return address ? { kind: "url", label: compactText(address, 53) } : null;
  }
  if (url.protocol === "file:") {
    const components = pathComponents(url.pathname);
    return components.length > 0 ? { kind: "path", label: presentDestination(components) } : null;
  }
  if (url.protocol !== "http:" && url.protocol !== "https:") return null;

  const origin = url.host.replace(/^www\./iu, "");
  if (!origin) return null;
  const components = pathComponents(url.pathname);
  const destination = components.at(-1);
  return {
    kind: "url",
    label: destination
      ? `${compactText(origin, compactOriginLength)} › ${compactText(destination, compactDestinationLength)}`
      : compactText(origin, compactOriginLength + compactDestinationLength + 1),
  };
}

function compactTextNodeReferences(textNode) {
  const source = textNode.data;
  const paths = referenceRanges(source).filter((range) => range.kind === "path");
  if (paths.length === 0) return;

  const fragment = document.createDocumentFragment();
  let cursor = 0;
  for (const path of paths) {
    fragment.append(source.slice(cursor, path.from));
    const label = document.createElement("a");
    label.className = "oneview-compact-reference";
    const navigation = new URL(pathNavigationURL);
    navigation.searchParams.set("path", path.source);
    label.href = navigation.href;
    label.dataset.oneviewPath = path.source;
    label.title = path.source;
    label.textContent = path.label;
    fragment.append(label);
    cursor = path.to;
  }
  fragment.append(source.slice(cursor));
  textNode.replaceWith(fragment);
}

function pathComponents(path) {
  return path
    .split("/")
    .filter((component) => component && component !== "." && component !== ".." && component !== "~")
    .map(safeDecode);
}

function presentDestination(components) {
  const destination = compactText(components.at(-1), compactDestinationLength + 8);
  const parent = components.length > 1 ? compactText(components.at(-2), compactOriginLength) : null;
  return parent ? `${parent} › ${destination}` : destination;
}

function safeDecode(value) {
  try {
    return decodeURIComponent(value);
  } catch {
    return value;
  }
}

function compactText(value, maximumLength) {
  const characters = [...value];
  if (characters.length <= maximumLength) return value;
  const headLength = Math.ceil((maximumLength - 1) * 0.6);
  const tailLength = maximumLength - headLength - 1;
  return `${characters.slice(0, headLength).join("")}…${characters.slice(-tailLength).join("")}`;
}
