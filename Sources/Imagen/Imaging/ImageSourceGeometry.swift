import CoreGraphics

enum ImageSourceGeometry: Equatable {
    case pixels(CGSize)
    case points(CGSize)

    var size: CGSize {
        switch self {
        case let .pixels(size), let .points(size): size
        }
    }

    var isResolutionIndependent: Bool {
        if case .points = self { return true }
        return false
    }

    func naturalPointSize(backingScale: CGFloat) -> CGSize {
        switch self {
        case let .pixels(size):
            let scale = max(backingScale, 1)
            return CGSize(width: size.width / scale, height: size.height / scale)
        case let .points(size):
            return size
        }
    }
}
