import CoreGraphics

enum ImageSourceGeometry: Equatable {
    case pixels(CGSize)
    case points(CGSize)
    case inferredPoints(CGSize)

    var size: CGSize {
        switch self {
        case let .pixels(size), let .points(size), let .inferredPoints(size): size
        }
    }

    var isResolutionIndependent: Bool {
        switch self {
        case .pixels:
            false
        case .points, .inferredPoints:
            true
        }
    }

    var isInferred: Bool {
        if case .inferredPoints = self { return true }
        return false
    }

    func naturalPointSize(backingScale: CGFloat) -> CGSize {
        switch self {
        case let .pixels(size):
            let scale = max(backingScale, 1)
            return CGSize(width: size.width / scale, height: size.height / scale)
        case let .points(size), let .inferredPoints(size):
            return size
        }
    }
}
