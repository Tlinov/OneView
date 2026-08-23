import Foundation
import OneView

/// A release-profile capability that translates trace commands into the
/// existing `ViewerModel` navigation owner. A navigation response originates
/// from the accepted surface-mount receipt, after the new surface is visible.
@MainActor
final class PresentationTraceNavigationChannel {
    private struct PendingRequest {
        let request: PresentationTraceWireProtocol.Request
        let expectedAsset: ImageAsset?
        var responseSinks: [PresentationTraceResponseSink]
    }

    private let namespace: String
    private let transport: any PresentationTraceTransport
    private weak var viewer: ViewerModel?
    private var pendingRequest: PendingRequest?
    private var lastMountedAsset: ImageAsset?
    private var lastMountedFamily: PresentationTraceWireProtocol.Family?
    private var completedResponses: [UUID: PresentationTraceWireProtocol.Response] = [:]
    private var completedRequestOrder: [UUID] = []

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
    }

    func stop() {
        transport.stop()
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

        switch request.command {
        case .ready:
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
                    expectedAsset: nil,
                    responseSinks: [responseSink]
                )
            }
        case .next:
            navigate(request, direction: 1, viewer: viewer, responseSink: responseSink)
        case .previous:
            navigate(request, direction: -1, viewer: viewer, responseSink: responseSink)
        case .pause:
            viewer.suspendPlayback()
            respond(
                to: request,
                acknowledgement: .applied,
                responseSinks: [responseSink]
            )
        }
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
