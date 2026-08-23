import CoreGraphics
@testable import OneView
@testable import OneViewApplication
import Testing

struct ViewerWindowMorphTimingPolicyTests {
    private let policy = ViewerWindowMorphTimingPolicy()

    @Test func largerRelativeShapeChangesTakeLonger() {
        let source = frame(width: 800, height: 600)
        let near = policy.duration(from: source, to: frame(width: 880, height: 660))
        let doubled = policy.duration(from: source, to: frame(width: 1600, height: 1200))
        let quadrupled = policy.duration(from: source, to: frame(width: 3200, height: 2400))

        #expect(near < doubled)
        #expect(doubled < quadrupled)
    }

    @Test func expansionAndContractionByTheSameFactorTakeEqualTime() {
        let source = frame(width: 800, height: 600)
        let expansion = policy.duration(
            from: source,
            to: frame(width: 3200, height: 2400)
        )
        let contraction = policy.duration(
            from: source,
            to: frame(width: 200, height: 150)
        )

        #expect(abs(expansion - contraction) < 0.000_001)
    }

    @Test func eachDoublingAddsAStableAmountOfOrientationTime() {
        let source = frame(width: 800, height: 600)
        let doubled = policy.duration(from: source, to: frame(width: 1600, height: 1200))
        let quadrupled = policy.duration(from: source, to: frame(width: 3200, height: 2400))
        let eightfold = policy.duration(from: source, to: frame(width: 6400, height: 4800))

        #expect(abs(doubled - 0.27) < 0.000_001)
        #expect(abs(quadrupled - 0.36) < 0.000_001)
        #expect(abs(eightfold - 0.45) < 0.000_001)
    }

    @Test func theLargestAxisOwnsTimingAcrossAspectRatioChanges() {
        let source = frame(width: 800, height: 600)
        let widthChangesMost = policy.duration(
            from: source,
            to: frame(width: 3200, height: 1200)
        )
        let heightChangesMost = policy.duration(
            from: source,
            to: frame(width: 1600, height: 2400)
        )

        #expect(abs(widthChangesMost - 0.36) < 0.000_001)
        #expect(abs(heightChangesMost - 0.36) < 0.000_001)
    }

    @Test func extremeAndInvalidGeometryRemainBounded() {
        let source = frame(width: 800, height: 600)
        let extreme = policy.duration(
            from: source,
            to: frame(width: 80000, height: 60000)
        )
        let invalid = policy.duration(
            from: frame(width: 0, height: 600),
            to: source
        )

        #expect(abs(extreme - 0.46) < 0.000_001)
        #expect(abs(invalid - 0.18) < 0.000_001)
    }

    private func frame(width: CGFloat, height: CGFloat) -> CGRect {
        CGRect(x: 100, y: 100, width: width, height: height)
    }
}
