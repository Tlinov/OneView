import AppKit
import Foundation
import OneView
@preconcurrency import WebKit

extension OneViewRuntimeVerification {
    static func validatedNetworkProbeURL(_ value: String?) throws -> URL {
        guard let value,
              let components = URLComponents(string: value),
              components.scheme == "http",
              components.host == "127.0.0.1",
              components.port != nil,
              components.path == "/oneview-runtime-network-probe",
              components.query == nil,
              components.fragment == nil,
              components.user == nil,
              components.password == nil,
              let url = components.url
        else {
            throw OneViewRuntimeVerificationError.invalidNetworkProbe
        }
        return url
    }

    func exerciseSVGJourney(
        fixtureURL: URL,
        networkProbeURL: URL,
        viewer: ViewerModel,
        window: NSWindow
    ) async throws -> SVGSecurityEvidence {
        let networkControlResult = try await observeReachableNetworkControl(
            at: networkProbeURL
        )
        viewer.open(fixtureURL)
        let presentation = try await waitForMountedSVG(
            fixtureURL: fixtureURL,
            viewer: viewer,
            window: window
        )
        let authored = try await observeAuthoredContent(in: presentation)
        let networkResult = try await observeNetworkBlock(
            at: networkProbeURL,
            in: presentation
        )
        let topLevelProtocol = try await observeTopLevelNavigationBlock(in: presentation)
        guard let windowAccessibility = Self.accessibilityElement(
            identifier: "viewer.window",
            in: window
        ) else {
            throw OneViewRuntimeVerificationError.missingInterface("SVG viewer window")
        }
        return SVGSecurityEvidence(
            fileName: fixtureURL.lastPathComponent,
            model: Self.modelEvidence(for: viewer),
            siblingStyle: authored.siblingStyle,
            authoredScript: authored.authoredScript,
            interactionCount: authored.interactionCount,
            networkControlResult: networkControlResult,
            networkResult: networkResult,
            topLevelProtocol: topLevelProtocol,
            windowAccessibility: windowAccessibility
        )
    }
}

private extension OneViewRuntimeVerification {
    func observeReachableNetworkControl(at url: URL) async throws -> String {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 80, height: 80),
                                configuration: configuration)
        defer { webView.stopLoading() }
        let urlLiteral = try javaScriptLiteral(url.absoluteString)
        webView.loadHTMLString(
            """
            <!doctype html><script>
              window.__oneviewNetworkControl = 'pending';
              fetch(\(urlLiteral))
                .then(response => response.text())
                .then(body => {
                  window.__oneviewNetworkControl =
                    body === 'oneview-network-probe' ? 'loaded' : 'wrong-response';
                })
                .catch(() => { window.__oneviewNetworkControl = 'blocked'; });
            </script>
            """,
            baseURL: nil
        )
        return try await waitForRuntimeString(
            description: "SVG network control",
            expected: "loaded"
        ) {
            try await webView.evaluateJavaScript("window.__oneviewNetworkControl")
        }
    }

    func waitForMountedSVG(
        fixtureURL: URL,
        viewer: ViewerModel,
        window: NSWindow
    ) async throws -> SVGPresentationController {
        try await waitUntil(description: "mounted SVG security journey") {
            guard viewer.presentationHandoff == nil,
                  case let .presented(asset, .svg(presentation)) = viewer.state,
                  asset.url.standardizedFileURL == fixtureURL.standardizedFileURL,
                  viewer.visibleFileContext?.asset.presentationSessionID
                  == asset.presentationSessionID,
                  let windowEvidence = Self.accessibilityElement(
                      identifier: "viewer.window",
                      in: window
                  ),
                  windowEvidence.treeValues.contains(fixtureURL.lastPathComponent)
            else { return nil }
            return presentation
        }
    }

    func observeAuthoredContent(
        in presentation: SVGPresentationController
    ) async throws -> RuntimeSVGAuthoredEvidence {
        let value = try await presentation.evaluateInSVGDocument(
            """
            (() => {
              const target = document.getElementById('runtime-target');
              target.dispatchEvent(new MouseEvent('click', { bubbles: true }));
              return {
                fill: getComputedStyle(target).fill,
                script: document.documentElement.getAttribute('data-script'),
                clicks: Number(document.documentElement.getAttribute('data-clicks') || 0)
              };
            })()
            """
        )
        guard let payload = value as? [String: Any],
              let siblingStyle = payload["fill"] as? String,
              siblingStyle == "rgb(17, 101, 203)",
              let authoredScript = payload["script"] as? String,
              authoredScript == "executed",
              let interactionCount = (payload["clicks"] as? NSNumber)?.intValue,
              interactionCount == 1
        else {
            throw OneViewRuntimeVerificationError.missingInterface(
                "SVG sibling style or authored interaction"
            )
        }
        return RuntimeSVGAuthoredEvidence(
            siblingStyle: siblingStyle,
            authoredScript: authoredScript,
            interactionCount: interactionCount
        )
    }

    func observeNetworkBlock(
        at url: URL,
        in presentation: SVGPresentationController
    ) async throws -> String {
        let urlLiteral = try javaScriptLiteral(url.absoluteString)
        _ = try await presentation.evaluateInSVGDocument(
            """
            window.__oneviewNetworkResult = 'pending';
            fetch(\(urlLiteral))
              .then(() => { window.__oneviewNetworkResult = 'loaded'; })
              .catch(() => { window.__oneviewNetworkResult = 'blocked'; });
            true
            """
        )
        return try await waitForRuntimeString(
            description: "SVG network isolation",
            expected: "blocked"
        ) {
            try await presentation.evaluateInSVGDocument(
                "window.__oneviewNetworkResult"
            )
        }
    }

    func observeTopLevelNavigationBlock(
        in presentation: SVGPresentationController
    ) async throws -> String {
        _ = try await presentation.evaluateInSVGDocument(
            """
            window.__oneviewTopLevelEscapeAttempted = true;
            window.location.href = 'https://example.invalid/oneview-escape';
            true
            """
        )
        let topLevelProtocol = try await waitForRuntimeString(
            description: "SVG top-level navigation",
            expected: "oneview-svg:"
        ) {
            try await presentation.evaluateInSVGDocument("window.location.protocol")
        }
        let escapeAttempted = try await presentation.evaluateInSVGDocument(
            "window.__oneviewTopLevelEscapeAttempted"
        ) as? Bool
        guard escapeAttempted == true else {
            throw OneViewRuntimeVerificationError.missingInterface(
                "SVG top-level navigation attempt"
            )
        }
        return topLevelProtocol
    }

    func waitForRuntimeString(
        description: String,
        expected: String,
        operation: @MainActor () async throws -> Any?
    ) async throws -> String {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        repeat {
            let observed = try? await operation()
            if observed as? String == expected { return expected }
            try await Task.sleep(for: .milliseconds(25))
        } while clock.now < deadline
        throw OneViewRuntimeVerificationError.timedOut(description)
    }

    func javaScriptLiteral(_ value: String) throws -> String {
        let data = try JSONEncoder().encode(value)
        guard let literal = String(data: data, encoding: .utf8) else {
            throw OneViewRuntimeVerificationError.invalidNetworkProbe
        }
        return literal
    }
}

private struct RuntimeSVGAuthoredEvidence {
    let siblingStyle: String
    let authoredScript: String
    let interactionCount: Int
}
