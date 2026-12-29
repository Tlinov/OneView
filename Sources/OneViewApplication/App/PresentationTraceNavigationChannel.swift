import AppKit
import Combine
import Foundation
import OneView
import OSLog

/// A release-profile capability that translates trace commands into the
/// existing `ViewerModel` navigation owner. A navigation response originates
/// from an accepted surface mount after drawing the exposed native window.
@MainActor
final class PresentationTraceNavigationChannel {
    private struct PendingRequest {
        let request: PresentationTraceWireProtocol.Request
        var expectedAsset: ImageAsset?
        var responseSinks: [PresentationTraceResponseSink]
    }

    private struct MountedSurface {
        let asset: ImageAsset
        let presentation: PreparedPresentation
        var didDraw = false
    }

    private let namespace: String
    private let transport: any PresentationTraceTransport
    private weak var viewer: ViewerModel?
    private var openingObservation: AnyCancellable?
    private var pendingRequest: PendingRequest?
    private var mountedSurface: MountedSurface?
    private lazy var exposure = PresentationTraceWindowExposure { [weak self] in
        self?.exposureDidChange()
    }

    private var drawScheduled = false
    private var completedResponses: [UUID: PresentationTraceWireProtocol.Response] = [:]
    private var completedRequestOrder: [UUID] = []
    private var measurementInterval: OSSignpostIntervalState?
    private var measurementInterrupted = false

    init?(
        namespace: String,
        transport: (any PresentationTraceTransport)? = nil
    ) {
        guard let canonical = PresentationTraceWireProtocol.canonicalNamespace(namespace) else {
            return nil
        }
        self.namespace = canonical
        self.transport = transport ?? NamedPipePresentationTraceTransport()
    }

    func start(viewer: ViewerModel) throws {
        self.viewer = viewer
        try transport.start(namespace: namespace) { [weak self] payload, responseSink in
            self?.receive(payload, responseSink: responseSink)
        }
        openingObservation = viewer.pending.$asset.sink { [weak self] asset in
            guard let self else { return }
            if let asset, pendingRequest?.expectedAsset == nil {
                pendingRequest?.expectedAsset = asset
            }
            guard asset == nil else { return }
            // @Published emits before assignment. Inspect the completed opening
            // after its failure or cancellation has restored the visible state.
            DispatchQueue.main.async { [weak self] in
                self?.completeUnavailableOpeningIfNeeded()
            }
        }
    }

    func stop() {
        endMeasurementIfNeeded()
        transport.stop()
        openingObservation = nil
        viewer = nil
        pendingRequest = nil
        mountedSurface = nil
        exposure.bind(nil)
        drawScheduled = false
    }

    func bindWindow(_ window: NSWindow) {
        exposure.bind(window)
    }

    func presentationDidMount(asset: ImageAsset, presentation: PreparedPresentation) {
        guard let viewer,
              case let .presented(visibleAsset, visiblePresentation) = viewer.state,
              visibleAsset.presentationSessionID == asset.presentationSessionID,
              visiblePresentation.sharesLifecycleOwner(with: presentation)
        else { return }
        mountedSurface = MountedSurface(asset: asset, presentation: presentation)
        scheduleNativeDraw()
    }

    private func exposureDidChange() {
        if !exposure.isExposed, measurementInterval != nil {
            measurementInterrupted = true
            endMeasurementIfNeeded()
            if let pendingRequest { complete(pendingRequest.request, acknowledgement: .unavailable) }
        }
        // Key, activation and occlusion notifications can arrive in the same
        // ordering operation, before AppKit finishes updating all three flags.
        // Recheck a waiting request on the main queue even if this snapshot
        // is still hidden. drawIfExposed checks the real window on both sides.
        if pendingRequest != nil || exposure.isExposed { scheduleNativeDraw() }
    }

    private func scheduleNativeDraw() {
        guard !drawScheduled else { return }
        drawScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            drawScheduled = false
            guard let viewer, let mountedSurface,
                  currentPresentationMatchesLastMount(in: viewer), exposure.drawIfExposed(),
                  currentPresentationMatchesLastMount(in: viewer),
                  self.mountedSurface?.asset.presentationSessionID == mountedSurface.asset.presentationSessionID,
                  self.mountedSurface?.presentation.sharesLifecycleOwner(with: mountedSurface.presentation) == true
            else { return }
            self.mountedSurface?.didDraw = true
            guard let pendingRequest,
                  pendingRequest.expectedAsset.map({ expected in
                      expected.id == mountedSurface.asset.id
                          && expected.presentationSessionID == mountedSurface.asset.presentationSessionID
                  }) ?? true
            else { return }
            complete(pendingRequest.request, acknowledgement: .mounted, family: mountedSurface.presentation.traceFamily)
        }
    }

    private func receive(_ payload: String, responseSink: PresentationTraceResponseSink) {
        guard let request = PresentationTraceWireProtocol.decodeRequest(payload) else { return }
        if let completed = completedResponses[request.id] {
            send(completed, to: [responseSink])
            return
        }
        if pendingRequest?.request.id == request.id {
            pendingRequest?.responseSinks.append(responseSink)
            return
        }
        guard pendingRequest == nil else {
            send(
                .init(requestID: request.id, acknowledgement: .busy),
                to: [responseSink]
            )
            return
        }
        guard let viewer else {
            respond(
                to: request,
                acknowledgement: .unavailable,
                responseSinks: [responseSink]
            )
            return
        }

        handle(request, viewer: viewer, responseSink: responseSink)
    }

    private func handle(
        _ request: PresentationTraceWireProtocol.Request,
        viewer: ViewerModel,
        responseSink: PresentationTraceResponseSink
    ) {
        switch request.command {
        case .ready:
            receiveReady(request, viewer: viewer, responseSink: responseSink)
        case .next:
            navigate(request, direction: 1, viewer: viewer, responseSink: responseSink)
        case .previous:
            navigate(request, direction: -1, viewer: viewer, responseSink: responseSink)
        case .pause:
            receivePause(request, viewer: viewer, responseSink: responseSink)
        case .beginMeasurement:
            receiveMeasurementStart(request, responseSink: responseSink)
        case .endMeasurement:
            receiveMeasurementEnd(request, responseSink: responseSink)
        }
    }

    private func receiveReady(
        _ request: PresentationTraceWireProtocol.Request,
        viewer: ViewerModel,
        responseSink: PresentationTraceResponseSink
    ) {
        if currentPresentationIsDrawn(in: viewer) {
            respond(
                to: request,
                acknowledgement: .mounted,
                family: mountedSurface?.presentation.traceFamily,
                responseSinks: [responseSink]
            )
        } else {
            pendingRequest = PendingRequest(
                request: request,
                expectedAsset: viewer.pendingAsset ?? viewer.selectedAsset,
                responseSinks: [responseSink]
            )
            completeUnavailableOpeningIfNeeded()
            scheduleNativeDraw()
        }
    }

    private func completeUnavailableOpeningIfNeeded() {
        guard let pendingRequest, let viewer,
              viewer.pendingAsset == nil,
              viewer.pendingCandidate == nil,
              viewer.presentationHandoff == nil
        else { return }
        let openingUnavailable: Bool = switch viewer.state {
        case .failed:
            true
        case .empty:
            // A startup-ready request can precede the initial file intent.
            pendingRequest.expectedAsset != nil
        case let .presented(asset, _):
            viewer.replacementFailure != nil
                || pendingRequest.expectedAsset.map {
                    $0.presentationSessionID != asset.presentationSessionID
                } == true
        }
        guard openingUnavailable else { return }
        complete(pendingRequest.request, acknowledgement: .unavailable)
    }

    private func receivePause(
        _ request: PresentationTraceWireProtocol.Request,
        viewer: ViewerModel,
        responseSink: PresentationTraceResponseSink
    ) {
        viewer.suspendPlayback()
        respond(
            to: request,
            acknowledgement: .applied,
            responseSinks: [responseSink]
        )
    }

    private func navigate(
        _ request: PresentationTraceWireProtocol.Request,
        direction: Int,
        viewer: ViewerModel,
        responseSink: PresentationTraceResponseSink
    ) {
        guard !measurementInterrupted else {
            respond(to: request, acknowledgement: .unavailable, responseSinks: [responseSink])
            return
        }
        guard let selectedIndex = viewer.selectedIndex else {
            respond(
                to: request,
                acknowledgement: .unavailable,
                responseSinks: [responseSink]
            )
            return
        }
        let targetIndex = selectedIndex + direction
        guard viewer.catalog.indices.contains(targetIndex) else {
            respond(
                to: request,
                acknowledgement: .unavailable,
                responseSinks: [responseSink]
            )
            return
        }
        pendingRequest = PendingRequest(
            request: request,
            expectedAsset: viewer.catalog[targetIndex],
            responseSinks: [responseSink]
        )
        if direction > 0 {
            viewer.showNext()
        } else {
            viewer.showPrevious()
        }
    }

    private func currentPresentationMatchesLastMount(in viewer: ViewerModel) -> Bool {
        guard let mountedSurface,
              case let .presented(asset, presentation) = viewer.state
        else { return false }
        return asset.id == mountedSurface.asset.id
            && asset.presentationSessionID == mountedSurface.asset.presentationSessionID
            && presentation.sharesLifecycleOwner(with: mountedSurface.presentation)
            && viewer.pendingCandidate == nil
    }

    private func complete(
        _ request: PresentationTraceWireProtocol.Request,
        acknowledgement: PresentationTraceWireProtocol.Acknowledgement,
        family: PresentationTraceWireProtocol.Family? = nil
    ) {
        let responseSinks = pendingRequest?.request.id == request.id
            ? pendingRequest?.responseSinks ?? []
            : []
        if pendingRequest?.request.id == request.id {
            pendingRequest = nil
        }
        respond(
            to: request,
            acknowledgement: acknowledgement,
            family: family,
            responseSinks: responseSinks
        )
    }

    private func respond(
        to request: PresentationTraceWireProtocol.Request,
        acknowledgement: PresentationTraceWireProtocol.Acknowledgement,
        family: PresentationTraceWireProtocol.Family? = nil,
        responseSinks: [PresentationTraceResponseSink]
    ) {
        let response = PresentationTraceWireProtocol.Response(
            requestID: request.id,
            acknowledgement: acknowledgement,
            family: family
        )
        remember(response)
        send(response, to: responseSinks)
    }

    private func remember(_ response: PresentationTraceWireProtocol.Response) {
        completedResponses[response.requestID] = response
        completedRequestOrder.append(response.requestID)
        if completedRequestOrder.count > 64 {
            let expired = completedRequestOrder.removeFirst()
            completedResponses.removeValue(forKey: expired)
        }
    }

    private func send(
        _ response: PresentationTraceWireProtocol.Response,
        to responseSinks: [PresentationTraceResponseSink]
    ) {
        let payload = PresentationTraceWireProtocol.encode(response)
        for responseSink in responseSinks {
            responseSink.send(payload)
        }
    }
}

private extension PresentationTraceNavigationChannel {
    private func currentPresentationIsDrawn(in viewer: ViewerModel) -> Bool {
        currentPresentationMatchesLastMount(in: viewer)
            && mountedSurface?.didDraw == true && exposure.isExposed
    }

    private func receiveMeasurementStart(
        _ request: PresentationTraceWireProtocol.Request,
        responseSink: PresentationTraceResponseSink
    ) {
        guard measurementInterval == nil else {
            respond(to: request, acknowledgement: .busy, responseSinks: [responseSink])
            return
        }
        guard !measurementInterrupted, let viewer, currentPresentationIsDrawn(in: viewer) else {
            respond(to: request, acknowledgement: .unavailable, responseSinks: [responseSink])
            return
        }
        measurementInterval = PresentationInstrumentation.signposter.beginInterval(
            "ProfilePresentationTransitions",
            id: PresentationInstrumentation.signposter.makeSignpostID()
        )
        respond(to: request, acknowledgement: .applied, responseSinks: [responseSink])
    }

    private func receiveMeasurementEnd(
        _ request: PresentationTraceWireProtocol.Request,
        responseSink: PresentationTraceResponseSink
    ) {
        guard measurementInterval != nil else {
            respond(to: request, acknowledgement: .unavailable, responseSinks: [responseSink])
            return
        }
        endMeasurementIfNeeded()
        respond(to: request, acknowledgement: .applied, responseSinks: [responseSink])
    }

    private func endMeasurementIfNeeded() {
        guard let measurementInterval else { return }
        PresentationInstrumentation.signposter.endInterval(
            "ProfilePresentationTransitions",
            measurementInterval
        )
        self.measurementInterval = nil
    }
}

@MainActor
extension PreparedPresentation {
    var traceFamily: PresentationTraceWireProtocol.Family {
        switch self {
        case .raster: .raster
        case .pdf: .pdf
        case .svg: .svg
        case .video: .video
        case .text: .text
        case .systemPreview: .systemPreview
        }
    }
}
