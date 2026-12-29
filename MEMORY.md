# OneView domain map

The [user guide and local commands](README.md) cover supported formats, shortcuts,
builds and performance checks. This map points to the code that owns each decision.

## Presentation lifetime

- `OneViewKit` exposes the `OneView` target. `OneViewContentController` uses
  `EmbeddedPresentationSession` for interactive embedding. `OneViewPreviewService`
  coalesces passive stills. `OneViewApplication` owns the app windows, menus and
  preferences. Only the executable `OneViewApp` depends on Sparkle.
- `ViewerModel.State` identifies the committed presentation. `pendingAsset` holds
  the new intent. The app and embedded session each allow one pending candidate.
  `PresentationCandidateFactory` resolves the family, prepares a stable source
  and waits for the first frame. A candidate can commit once or be discarded.
  The previous presentation retires after the matching native view mounts.
- File menus, title and actions use `visibleFileContext`. A loading target cannot
  silently take ownership of the displayed file. `ViewerWindowCoordinator` manages
  the window and its preparation surface. `ViewerWindowBinding` synchronizes title,
  accessibility and native window controls with the viewer.
- `ViewerPresentationGeometryController` owns the current zoom and camera.
  `ViewerWindowSizingPolicy` computes the window bounds. `MediaScrollGestureRouter`
  assigns scroll gestures to the viewport or a single navigation action. Inertia
  cannot change files. At a real edge, navigation requires additional finger travel.

## File selection and resources

- `Sources/OneView/Resources/SupportedFormats.json` drives classification, syntax,
  Launch Services declarations and default-association eligibility. English and
  Russian strings come from `Localizable.xcstrings` through `OneViewResourceBundle`.
- `FolderCatalogDiscovery` enumerates one directory off the main actor and observes
  caller cancellation. It queries system assignments once per other extension.
  `FolderCatalog` filters and sorts by cached names using Finder order. Normalize
  file URLs before matching the selection, including `/var` and `/private/var`.
  Multi-file selections keep their own order. A presentation session distinguishes
  repeated URLs. File mutations verify the accepted directory entry inside the
  coordinated operation and rebase any pending navigation rollback.
- `NeighborPrefetchController` tracks the two adjacent files and their fingerprints.
  `DocumentPagePrefetchController` tracks adjacent raster pages. A selected decode
  survives until a visible consumer can join. A superseded unresolved request stops.
  File replacement at the same path invalidates the warm source immediately.
- `PresentationMemoryBudget` orders reservations by visible, requested preview,
  prefetch, then passive work. Memory pressure releases retained artifacts and
  cancels speculative work. A requested preview can finish for its caller. The
  old pressure epoch prevents its return to the cache.
  Its counters cover managed allocations. Use process measurements for the opaque
  memory inside native engines.
- `PresentationSourceRepository` coalesces preparation by fingerprint, family and
  requested URL. A visible consumer promotes an existing read and its reservation.
  A video neighbor
  retains a validated `AVURLAsset` and loaded keys only while its target lease is
  active. Playback starts in `VideoPlaybackController`. Quick Look keeps its exact
  preview cover until the interactive surface has painted stable frames.

## Rendering and reading

- `RasterPipeline` owns ImageIO decoding, shared requests, cancellation per consumer
  and the byte-limited cache. `ImageRenderPolicy` computes resolution from geometry,
  magnification and display scale. The visible long edge depends on aspect ratio
  and a 256 MiB pixel budget. Neighbors use a 2048-pixel preview tier.
  `RasterWorkingSetPolicy` marks the highest tier allowed by the source and
  decoder memory limit. Higher requests can reuse that tier for the same frame
  and fingerprint. `RasterPlaybackSession` preserves frame timing across tiers.
- `RasterBandPlan` can split large opaque 8-bit images into independently
  decodable rows within that same tier. `PhotoshopBands` reads the merged RGB
  PackBits planes. `TIFFBands` sends contiguous LZW strips to ImageIO with
  their predictor and sampling alignment intact. `RasterBandPlan.decode` uses the
  original color space and one transform across overlapping output bands.
  Other layouts and insufficient scratch space take the whole-image ImageIO
  path. `RasterBandDecoderTests` compares the resulting pixels and ICC profiles
  with that path.
- `PDFPresentationController` owns the visible PDFKit objects on the main actor,
  page, selection, links, search and reading position. `PDFReloadRequest` prepares
  metadata and optional text-column geometry off the main actor. Both initial
  opening and reload reserve memory before opening the visible document. Only the
  current request for the matching file can replace it. The passive PDF executor
  keeps its own PDFKit objects inside its serial operation. `PDFPageThumbnails`
  requests only needed pages at the display scale. Its private document store
  observes the reader’s fingerprint, memory budget and page rotations.
- `SVGPreparedSourceLoader` captures bytes, geometry and a resource root.
  `SVGResourceSchemeHandler` serves the snapshot and authorized descriptors for
  relative resources. `SVGPresentationController` owns the isolated WebKit
  document, playback, script policy and recovery. Static turbulence drawings
  reuse a bounded opening frame keyed by digest and appearance. At high zoom
  WebKit renders the visible region at display density.
- For the first SVG, the Open panel selection or an admitted adjacent SVG
  can start WebContent and its graphics connection on one empty page. The
  reservation has no file route or navigation. It expires on idle or pressure
  and only a matching script policy can take it. An immediate open overlaps
  view creation with the source read. The live document must still pass every
  first-frame check. A new file window stages at the actual viewport before
  attaching the SwiftUI viewer, avoiding layout of the empty screen.
- `WebKitFrameProbe` matches navigation, script, animation-frame and snapshot
  results to the current operation and its deadline. Late callbacks cannot accept
  an abandoned presentation.

## Text

- `EditableTextDocument` owns the source, encoding, fingerprint and serialized saves.
  It prepares mutable UTF-16 storage before editing. A transaction validates all
  original offsets and scalar boundaries before applying changes in reverse order.
  A save reads a stable snapshot. Composition defers autosave and an external
  change preserves the user's edits for recovery.
- `TextDraftJournal` serializes each document's baseline, edit deltas and cleanup.
  `OneViewDraftStore` commits one revision at a time in a per-profile SQLite database.
  A process lock keeps an active document out of the recovery list. Only a
  verified save, a verified copy or explicit discard resolves a draft.
  `RecoveredTextDrafts` owns the app panels. A library client supplies its own
  store and UI. Both owners retain unsaved text after a terminal WebKit failure.
- `TextPresentationController` owns the WebKit surface and bridge. Protocol v9 sends
  source when preparing the document and uses revisions for subsequent receipts.
  A revision gap requires an exact snapshot. A failed installation rolls back to
  the previous editor state before the cover retires. Switching reading/source
  modes preserves selection and undo history.
- `scripts/diagram-renderer/src` owns CodeMirror state, editing, geometry, syntax,
  previews and resource loading. Marker changes update the affected ranges.
  `MermaidDiagramRenderer` chooses the diagram engine and caches rendered SVG.
  `TextDocumentMath` renders TeX as MathML locally using Temml.
  Changes to the bridge require matching Swift and JavaScript changes and a
  reproducible rebuild of tracked resources.

## Verification

- `scripts/run-test-gates.py` discovers SwiftPM suites and runs native suites in
  separate processes. Check executed tests and desktop skips separately.
  `scripts/verify-oneviewkit-boundary.sh` also builds and runs a standalone consumer.
- `Resources/AppIcon.svg` is the icon source. Packaging creates the ICNS in the
  staged bundle. `scripts/verify-app.sh` regenerates and compares it independently.
- The [performance limits](Sources/OneView/Resources/ReleasePerformanceBudgets.json)
  and [fidelity corpus](Benchmarks/PresentationFidelityCorpus.json) are versioned.
  `scripts/profile-presentations.sh` accepts matching mounted families and ordinals.
  Its sampler follows the app and native-engine processes at 15 ms intervals.
  The analyzer checks continuous peak memory, boundary growth, commit times,
  hitches and potential hangs within the measured interval.
- [Local release checks](docs/audits/2026-08-28-principal/owners/RELEASE.md)
  bind the source, measurement inputs, eight receipt families and signed bundle.
  The [August audit evidence](docs/audits/2026-08-28-principal/evidence/) is immutable.
