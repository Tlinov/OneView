"""Select ordinary Swift suites from a change. Shared or unknown code needs the full run."""

from __future__ import annotations

from dataclasses import dataclass, field
import os
from pathlib import Path
import re
import subprocess


# The release commands supply these suites' inputs. Swift Testing owns all other
# suite discovery, including suites added after this file was written.
OPT_IN = {
    "DiagramRendererBenchmarkTests": "ONEVIEW_DIAGRAM_BENCHMARK",
    "NativePresentationBenchmarkTests": "ONEVIEW_NATIVE_PRESENTATION_BENCHMARK",
    "PerformanceBenchmarkTests": "ONEVIEW_BENCHMARK",
    "TextDocumentBenchmarkTests": "ONEVIEW_TEXT_BENCHMARK",
    "PresentationParityReleaseTests": "ONEVIEW_PRESENTATION_PARITY",
    "PresentationFidelityReleaseTests": "ONEVIEW_FIDELITY_RECEIPT",
    "PresentationFidelityCorpusTests": "ONEVIEW_FIDELITY_EVIDENCE",
    "PresentationFidelitySVGEmbeddedFontTests": "ONEVIEW_FIDELITY_EVIDENCE",
    "PresentationFidelityPDFEvidenceTests": "ONEVIEW_FIDELITY_EVIDENCE",
    "PresentationFidelityRasterEvidenceTests": "ONEVIEW_FIDELITY_EVIDENCE",
    "PresentationFidelityTextEvidenceTests": "ONEVIEW_FIDELITY_EVIDENCE",
    "PresentationFidelityVideoEvidenceTests": "ONEVIEW_FIDELITY_EVIDENCE",
}

# Only production files with a single format owner are eligible. The shared
# factory, window, decoder infrastructure and WebKit bridge take the full path.
FORMATS = (
    (("SVG", "ZoomableSVG"), ("SVG", "OneViewApplicationLaunchIntegration")),
    (("PDF", "OneViewPDF"), ("PDF",)),
    (("Video", "ZoomableVideo", "PassiveVideo"), ("Video", "PresentationSourceRepositoryVideo")),
    (("Raster", "ImageIORaster"), ("Raster", "ImageIORaster", "ImageRenderPolicy")),
    (("QuickLook", "SystemPreview", "ZoomableSystemPreview"), ("QuickLook", "SystemPreview")),
    (("TextDocument", "EditableTextDocument", "TextRenderer", "TextPresentation"),
     ("Text", "Markdown", "ViewerText", "ViewerMarkdown", "ViewerModelText", "OneViewTextApplicationLaunch")),
)
INTEGRATION = {"PresentationCandidateFactoryTests", "OneViewEmbeddingTests", "ViewerDocumentNavigationIntegrationTests"}
# Format-specific entry points with consumers outside that format's test prefix.
# Values are suite names as returned by Swift Testing, not source file stems.
DEPENDENCIES = {
    "SVGPreparedSource": {
        "PresentationResolverTests", "PresentationSourceAdmissionPolicyTests", "OneViewMenuControllerTests",
    },
    "TextDocumentLoader": {
        "PresentationResolverTests", "PresentationSourceAdmissionPolicyTests", "SourceRepositoryAdmissionTests",
        "PresentationSourceRepositoryTests", "NeighborPrefetchControllerTests", "FrozenTextNavigationTests",
        "ViewerPlaceholderNavigationTests", "MediaFileActionControllerTests", "ViewerModelTests",
    },
    "RasterPipeline": {
        "DocumentPagePreviewProviderTests", "DocumentPagePrefetchControllerTests", "NeighborPrefetchControllerTests",
        "FramePlaybackControllerTests", "ViewerPagePrefetchTests", "ViewerPagePresentationLifecycleTests",
        "OneViewPreviewRetentionAndPlaybackTests", "ViewerLifecycleTests", "OneViewApplicationLaunchIntegrationTests",
        "ViewerHostedZoomIntegrationTests", "ViewerBehaviorIntegrationTests", "ViewerWindowCanvasSyncIntegrationTests",
        "PresentationTraceNavigationChannelTests", "ViewerZoomWindowIntegrationTests",
        "OneViewHotFailureAccessibilityTests", "PDFPresentationIntegrationTests", "ViewerModelTests",
    },
}
TEST_DIRECTORIES = (
    "Tests/OneViewTests/Core/",
    "Tests/OneViewTests/Application/",
    "Tests/OneViewTests/Native/",
)
# A file exposing other top-level symbols can serve several suites.
TEST_DECLARATION = re.compile(
    r"^(?:(?:final|indirect|nonisolated|internal|public) )*"
    r"(struct|class|extension|enum|actor|protocol|func|var|let|typealias)\s+(\w+)", re.MULTILINE
)


@dataclass
class Selection:
    mode: str
    prefixes: set[str] = field(default_factory=set)
    names: set[str] = field(default_factory=set)

    def matching(self, available: set[str]) -> set[str]:
        if self.mode == "all":
            return available.copy()
        prefixes = tuple(self.prefixes)
        return {name for name in available if name in self.names or name.startswith(prefixes)}


def changed_files(root: Path, base: str) -> set[str]:
    def git(*args: str) -> bytes:
        return subprocess.check_output(["git", *args], cwd=root)

    def paths(*args: str) -> set[str]:
        return {os.fsdecode(path) for path in git(*args).split(b"\0") if path}

    diff = ("--no-renames", "--name-only", "-z")
    revisions = []
    if base:
        revisions.append(git("rev-parse", "--verify", "--end-of-options", f"{base}^{{commit}}").decode().strip())
    files = paths("diff", "--cached", *diff, *revisions, "--")
    files.update(paths("diff", *diff, "--"))
    files.update(paths("ls-files", "--others", "--exclude-standard", "-z", "--"))
    if not base and not files:
        files = paths("diff-tree", "-r", "--diff-merges=first-parent", "--root", "--no-commit-id", *diff, "HEAD", "--")
    return files


def selection_for(files: set[str], root: Path) -> Selection:
    selected = Selection("focused")
    for filename in files:
        path = Path(filename)
        if filename in {"README.md", "MEMORY.md"} or (
            filename.startswith("docs/") and path.suffix == ".md" and "evidence" not in path.parts
        ):
            continue
        if path.suffix != ".swift":
            return Selection("all")
        if filename.startswith(("Sources/OneView/", "Sources/OneViewApplication/")):
            for sources, suites in FORMATS:
                if path.stem.startswith(sources):
                    selected.prefixes.update(suites)
                    selected.names.update(INTEGRATION)
                    selected.names.update(DEPENDENCIES.get(path.stem.split("+", 1)[0], ()))
                    break
            else:
                return Selection("all")
        elif filename.startswith(TEST_DIRECTORIES):
            file = root / path
            if not file.is_file():
                return Selection("all")
            declarations = TEST_DECLARATION.findall(file.read_text(encoding="utf-8"))
            owners = {name for kind, name in declarations
                      if kind in {"struct", "class", "extension"} and name.endswith("Tests")}
            if not owners or owners.intersection(OPT_IN) or any(name not in owners for _, name in declarations):
                return Selection("all")
            selected.names.update(owners)
        else:
            return Selection("all")
    return selected if selected.names or selected.prefixes else Selection("none")
