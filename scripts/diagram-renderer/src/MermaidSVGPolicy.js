import { MermaidRenderError, diagnostic } from "./MermaidRenderSupport.js";

export function prepareAccessibleSVG(rawSVG, engine, hash, vocabulary) {
  const documentNode = new DOMParser().parseFromString(rawSVG, "image/svg+xml");
  if (documentNode.querySelector("parsererror")) {
    throw new MermaidRenderError("Renderer returned malformed SVG", [
      diagnostic("invalid_svg", "Renderer returned malformed SVG"),
    ]);
  }
  const svg = documentNode.documentElement;
  if (svg.localName !== "svg") throw new MermaidRenderError("Renderer returned no SVG root");
  if (engine === "official") normalizeOfficialPalette(svg);
  svg.querySelectorAll("script,iframe,object,embed").forEach((node) => node.remove());
  svg.querySelectorAll("style").forEach((node) => {
    if (hasUnsafeStyleURL(node.textContent) || /@import\b/i.test(node.textContent)) node.remove();
  });
  [svg, ...svg.querySelectorAll("*")].forEach((node) => {
    for (const attribute of [...node.attributes]) {
      const name = attribute.name.toLowerCase();
      const value = attribute.value.trim();
      const lower = value.toLowerCase();
      const linkAttribute = name === "href" || name === "xlink:href" || name === "src";
      const paintAttribute = [
        "fill", "stroke", "filter", "clip-path", "mask",
        "marker", "marker-start", "marker-mid", "marker-end",
      ].includes(name);
      if (
        name.startsWith("on") ||
        lower.startsWith("javascript:") ||
        (linkAttribute && value !== "" && !value.startsWith("#")) ||
        ((paintAttribute || name === "style") && hasUnsafeStyleURL(value))
      ) {
        node.removeAttribute(attribute.name);
      }
    }
  });
  const titleID = `oneview-title-${hash.slice(0, 12)}`;
  const descID = `oneview-desc-${hash.slice(0, 12)}`;
  const directChildren = [...svg.children];
  const authoredTitle = directChildren
    .find((node) => node.localName === "title" && node.textContent.trim())
    ?.textContent.trim();
  const authoredDescription = directChildren
    .find((node) => node.localName === "desc" && node.textContent.trim())
    ?.textContent.trim();
  directChildren
    .filter((node) => node.localName === "title" || node.localName === "desc")
    .forEach((node) => node.remove());
  const title = documentNode.createElementNS("http://www.w3.org/2000/svg", "title");
  title.id = titleID;
  title.textContent = authoredTitle || vocabulary.diagramTitle;
  const desc = documentNode.createElementNS("http://www.w3.org/2000/svg", "desc");
  desc.id = descID;
  desc.textContent = authoredDescription
    || (engine === "beautiful"
      ? vocabulary.diagramDescriptionBeautiful
      : vocabulary.diagramDescriptionOfficial);
  svg.prepend(desc);
  svg.prepend(title);
  svg.setAttribute("role", "img");
  svg.setAttribute("aria-labelledby", `${titleID} ${descID}`);
  svg.setAttribute("data-oneview-engine", engine);
  const viewBox = (svg.getAttribute("viewBox") || "").trim().split(/[\s,]+/).map(Number);
  if (viewBox.length === 4 && Number.isFinite(viewBox[2]) && viewBox[2] > 0 && viewBox[2] <= 1200) {
    svg.style.setProperty("--oneview-svg-width", `${Math.ceil(viewBox[2])}px`);
  }
  svg.removeAttribute("height");
  svg.removeAttribute("width");
  return new XMLSerializer().serializeToString(svg);
}

function hasUnsafeStyleURL(value) {
  const source = String(value || "");
  const urls = source.matchAll(/url\(\s*(['"]?)(.*?)\1\s*\)/gi);
  for (const match of urls) {
    if (!match[2].trim().startsWith("#")) return true;
  }
  return false;
}

function normalizeOfficialPalette(svg) {
  const palette = new Map([
    ["#202124", "var(--ink, #202124)"],
    ["#000", "var(--ink, #202124)"],
    ["#f7f7f5", "var(--paper, #f7f7f5)"],
    ["#eeeeee", "var(--soft, rgba(30,32,36,.055))"],
    ["#f0f0ed", "var(--soft, rgba(30,32,36,.055))"],
    ["#cfd1d2", "var(--line, rgba(30,32,36,.12))"],
    ["#6c7076", "var(--muted, #6c7076)"],
    ["#003163", "var(--ink, #202124)"],
    ["#317d98", "var(--accent, #317d98)"],
    ["#e4ecef", "color-mix(in srgb,var(--accent, #317d98) 18%,var(--soft, rgba(30,32,36,.055)))"],
    ["#d9e7ec", "color-mix(in srgb,var(--accent, #317d98) 24%,var(--soft, rgba(30,32,36,.055)))"],
    ["#ff8888", "color-mix(in srgb,var(--accent, #317d98) 42%,var(--soft, rgba(30,32,36,.055)))"],
  ]);
  const colorPattern = /#(?:202124|f7f7f5|6c7076|eeeeee|f0f0ed|cfd1d2|003163|e4ecef|317d98|d9e7ec|ff8888|000)(?![0-9a-f])/gi;
  const replace = (value) => value.replace(colorPattern, (color) => palette.get(color.toLowerCase()) || color);
  for (const node of [svg, ...svg.querySelectorAll("*")]) {
    for (const attribute of [...node.attributes]) {
      const normalized = replace(attribute.value);
      if (normalized !== attribute.value) node.setAttribute(attribute.name, normalized);
    }
    if (node.localName === "style" && node.textContent) node.textContent = replace(node.textContent);
  }
}
