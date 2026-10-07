import Combine
import Foundation
import OneView
import OSLog

/// A release-profile capability that translates trace commands into the
/// existing `ViewerModel` navigation owner. A navigation response originates
/// from the accepted surface-mount receipt, after the new surface is visible.
@MainActor
final class PresentationTraceNavigationChannel {
    private struct PendingRequest {
        let request: PresentationTraceWireProtocol.Request
        var expectedAsset: ImageAsset?
        var responseSinks: [PresentationTraceResponseSink]
    }

    private let namespace: String
    private let transport: any PresentationTraceTransport
    private weak var viewer: ViewerModel?
    private var openingObservation: AnyCancellable?
    private var pendingRequest: PendingRequest?
    private var lastMountedAsset: ImageAsset?
    private var lastMountedFamily: PresentationTraceWireProtocol.Family?
    private var completedResponses: [UUID: PresentationTraceWireProtocol.Response] = [:]
    private var completedRequestOrder: [UUID] = []
    private var measurementInterval: OSSignpostIntervalState?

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
        openingObservation = viewer.$pendingAsset.sink { [weak self] asset in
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
        lastMountedAsset = nil
        lastMountedFamily = nil
    }

    func presentationDidMount(asset: ImageAsset, presentation: PreparedPresentation) {
        guard let viewer,
              case let .presented(visibleAsset, visiblePresentation) = viewer.state,
              visibleAsset.presentationSessionID == asset.presentationSessionID,
              visiblePresentation.sharesLifecycleOwner(with: presentation)
        else { return }
        lastMountedAsset = asset
        lastMountedFamily = presentation.traceFamily

        guard let pendingRequest,
              pendingRequest.expectedAsset.map({ expected in
                  expected.id == asset.id
                      && expected.presentationSessionID == asset.presentationSessionID
              }) ?? true
        else { return }
        complete(
            pendingRequest.request,
            acknowledgement: .mounted,
            family: presentation.traceFamily
        )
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
        if currentPresentationMatchesLastMount(in: viewer) {
            respond(
                to: request,
                acknowledgement: .mounted,
                family: lastMountedFamily,
                responseSinks: [responseSink]
            )
        } else {
            pendingRequest = PendingRequest(
                request: request,
                expectedAsset: viewer.pendingAsset ?? viewer.selectedAsset,
                responseSinks: [responseSink]
            )
            completeUnavailableOpeningIfNeeded()
        }
    }

    private func completeUnavailableOpeningIfNeeded() {
        guard let pendingRequest, let viewer,
              viewer.pendingAsset == nil,
              viewer.pendingCandidate == nil,
              viewer.presentationHandoff == nil
        else { return }
        let openingUnavailable: Bool
        switch viewer.state {
        case .failed:
            openingUnavailable = true
        case .empty:
            // A startup-ready request can precede the initial file intent.
            openingUnavailable = pendingRequest.expectedAsset != nil
        case let .presented(asset, _):
            openingUnavailable = viewer.replacementFailure != nil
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

    private func receiveMeasurementStart(
        _ request: PresentationTraceWireProtocol.Request,
        responseSink: PresentationTraceResponseSink
    ) {
        guard measurementInterval == nil else {
            respond(to: request, acknowledgement: .busy, responseSinks: [responseSink])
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

    private func navigate(
        _ request: PresentationTraceWireProtocol.Request,
        direction: Int,
        viewer: ViewerModel,
        responseSink: PresentationTraceResponseSink
    ) {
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
        guard let lastMountedAsset,
              case let .presented(asset, _) = viewer.state
        else { return false }
        return asset.id == lastMountedAsset.id
            && asset.presentationSessionID == lastMountedAsset.presentationSessionID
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
