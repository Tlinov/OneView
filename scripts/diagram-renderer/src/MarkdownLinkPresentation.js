const compactHostLength = 28;
const compactDestinationLength = 24;

export function compactLinkLabel(source) {
  if (typeof source !== "string") return null;
  const authored = source.trim();
  if (!authored || /\s/u.test(authored)) return null;

  const candidate = authored.startsWith("www.") ? `https://${authored}` : authored;
  let url;
  try {
    url = new URL(candidate);
  } catch {
    return null;
  }

  if (url.protocol === "mailto:") {
    const address = safeDecode(url.pathname);
    return address ? compactText(address, compactHostLength + compactDestinationLength) : null;
  }
  if (url.protocol === "file:") {
    const destination = lastPathSegment(url);
    return destination ? compactText(destination, compactHostLength + compactDestinationLength) : null;
  }
  if (url.protocol !== "http:" && url.protocol !== "https:") return null;

  const host = url.host.replace(/^www\./iu, "");
  if (!host) return null;
  const destination = lastPathSegment(url);
  if (!destination) return compactText(host, compactHostLength + compactDestinationLength);
  return `${compactText(host, compactHostLength)} › ${compactText(destination, compactDestinationLength)}`;
}

export function compactRenderedLinks(root) {
  for (const anchor of root.querySelectorAll("a[href]")) {
    if (anchor.childElementCount > 0) continue;
    const authoredLabel = anchor.textContent?.trim() ?? "";
    const compactLabel = compactLinkLabel(authoredLabel);
    if (!compactLabel || compactLabel === authoredLabel) continue;
    anchor.textContent = compactLabel;
    if (!anchor.hasAttribute("title")) anchor.title = anchor.getAttribute("href") ?? authoredLabel;
  }
}

function lastPathSegment(url) {
  const segments = url.pathname.split("/").filter(Boolean);
  return segments.length > 0 ? safeDecode(segments.at(-1)) : "";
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
