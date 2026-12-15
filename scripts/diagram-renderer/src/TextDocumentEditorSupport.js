export const bridgeVersion = 9;

export function validateProfile(profile) {
  if (!profile || typeof profile !== "object") throw new TypeError("Document presentation profile is required");
  if (profile.kind === "markdown" || profile.kind === "mermaid") return { kind: profile.kind };
  if (profile.kind === "source" && typeof profile.language === "string") {
    return {
      kind: "source",
      language: profile.language,
      wrapsLines: profile.wrapsLines === true || profile.wrapsLines === "true",
    };
  }
  throw new TypeError("Document presentation profile is invalid");
}

export function validateViewportPayload(payload) {
  if (!payload || payload.version !== bridgeVersion) {
    throw new TypeError("Unsupported viewport protocol version");
  }
  const numbers = [
    payload.revision,
    payload.pageWidth,
    payload.viewportWidth,
    payload.viewportHeight,
    payload.anchorX,
    payload.anchorY,
  ];
  if (!Number.isSafeInteger(payload.revision) || payload.revision <= 0
      || numbers.slice(1).some((value) => !Number.isFinite(value))
      || payload.pageWidth <= 0 || payload.viewportWidth <= 0 || payload.viewportHeight <= 0
      || payload.anchorX < 0 || payload.anchorX > 1
      || payload.anchorY < 0 || payload.anchorY > 1
      || (payload.restoredScrollLeft !== undefined
          && (!Number.isFinite(payload.restoredScrollLeft) || payload.restoredScrollLeft < 0))
      || (payload.restoredScrollTop !== undefined
          && (!Number.isFinite(payload.restoredScrollTop) || payload.restoredScrollTop < 0))
      || (payload.restoredCameraX !== undefined
          && !Number.isFinite(payload.restoredCameraX))
      || (payload.restoredCameraY !== undefined
          && !Number.isFinite(payload.restoredCameraY))) {
    throw new TypeError("Viewport payload is invalid");
  }
  return {
    revision: payload.revision,
    pageWidth: payload.pageWidth,
    viewportWidth: payload.viewportWidth,
    viewportHeight: payload.viewportHeight,
    anchorX: payload.anchorX,
    anchorY: payload.anchorY,
    resetsCamera: payload.resetsCamera === true,
    restoredScrollLeft: payload.restoredScrollLeft,
    restoredScrollTop: payload.restoredScrollTop,
    restoredCameraX: payload.restoredCameraX,
    restoredCameraY: payload.restoredCameraY,
  };
}

export function clamp(value, minimum, maximum) {
  return Math.min(Math.max(Number.isFinite(value) ? value : minimum, minimum), maximum);
}

export function plainProse(profile) {
  return profile.kind === "source" && profile.language === "plain";
}

export function readsLatex(profile) {
  return profile.kind === "source" && profile.language === "latex";
}

export function readsMarkdown(profile) {
  return profile.kind === "markdown" || plainProse(profile);
}

export function profileWrapsLines(profile) {
  return profile.kind !== "source" || profile.wrapsLines;
}

export function bridgeError(code, message) {
  const error = new Error(message);
  error.code = code;
  return error;
}

export function firstDiagramFailureCode(results) {
  for (const prepared of results.values()) {
    if (prepared.failure) return prepared.failure.diagnosticCodes[0];
  }
  return null;
}

export const emptyVocabulary = Object.freeze({
  version: 1,
  taskMarkComplete: "",
  taskMarkIncomplete: "",
  imageUnavailable: "",
  diagramFailureTitle: "",
  diagramFailureMessage: "",
  diagramOpenSource: "",
  diagramShowSource: "",
  diagramTitle: "",
  diagramDescriptionBeautiful: "",
  diagramDescriptionOfficial: "",
  codeMirrorPhrases: Object.freeze({}),
});

export function validateVocabulary(raw) {
  const keys = [
    "taskMarkComplete",
    "taskMarkIncomplete",
    "imageUnavailable",
    "diagramFailureTitle",
    "diagramFailureMessage",
    "diagramOpenSource",
    "diagramShowSource",
    "diagramTitle",
    "diagramDescriptionBeautiful",
    "diagramDescriptionOfficial",
  ];
  const phraseKeys = [
    "Control character",
    "Selection deleted",
    "current match",
    "on line",
  ];
  if (!raw || raw.version !== 1
      || keys.some((key) => typeof raw[key] !== "string" || raw[key].length === 0)
      || !raw.codeMirrorPhrases
      || phraseKeys.some((key) => typeof raw.codeMirrorPhrases[key] !== "string"
        || raw.codeMirrorPhrases[key].length === 0)) {
    const error = new TypeError("Text renderer vocabulary is invalid");
    error.code = "invalid_vocabulary";
    throw error;
  }
  const vocabulary = Object.fromEntries(keys.map((key) => [key, raw[key]]));
  vocabulary.version = raw.version;
  vocabulary.codeMirrorPhrases = Object.freeze(Object.fromEntries(
    phraseKeys.map((key) => [key, raw.codeMirrorPhrases[key]])
  ));
  return Object.freeze(vocabulary);
}
