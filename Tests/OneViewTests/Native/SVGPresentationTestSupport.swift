import AppKit
import Foundation
@testable import OneView
import Testing
import UniformTypeIdentifiers
@preconcurrency import WebKit

struct SVGTimeSample {
    let smilX: Double
}

extension SVGPresentationController {
    var capabilitySnapshot: PresentationCapabilities {
        PreparedPresentation.svg(self).capabilities
    }
}
