import CoreGraphics
@testable import OneView
import Testing

struct SVGLinearPathTests {
    @Test func readsImplicitLinesAndResetsRelativeOriginAfterClose() throws {
        let path = try #require(SVGLinearPath.make(" \tm10 10,2 1 -2+4h5-1v-1z m1 2L22 23 H45V19 Z \r\n"))
        let expected = CGMutablePath()
        expected.move(to: CGPoint(x: 10, y: 10))
        for point in [
            CGPoint(x: 12, y: 11), CGPoint(x: 10, y: 15), CGPoint(x: 15, y: 15),
            CGPoint(x: 14, y: 15), CGPoint(x: 14, y: 14),
        ] {
            expected.addLine(to: point)
        }
        expected.closeSubpath()
        expected.move(to: CGPoint(x: 11, y: 12))
        expected.addLine(to: CGPoint(x: 22, y: 23))
        expected.addLine(to: CGPoint(x: 45, y: 23))
        expected.addLine(to: CGPoint(x: 45, y: 19))
        expected.closeSubpath()
        #expect(path == expected)
    }

    @Test func parsesNumbersWithCompactSignsAndDecimalSeparators() throws {
        let path = try #require(SVGLinearPath.make("M+2.5e+1-.5 10E-1,.5L.5.25"))
        let expected = CGMutablePath()
        expected.move(to: CGPoint(x: 25, y: -0.5))
        expected.addLine(to: CGPoint(x: 1, y: 0.5))
        expected.addLine(to: CGPoint(x: 0.5, y: 0.25))
        #expect(path == expected)
    }

    @Test func reflectsOnlyThePrecedingCubicControl() throws {
        let path = try #require(SVGLinearPath.make("M1,1c1 2 3 4 5 6s2 3 5 6 1 4 9 2 V20 S18 21 27 30"))
        let expected = try #require(SVGLinearPath.make("""
        M1 1 C2 3 4 5 6 7 C8 9 8 10 11 13 C14 16 12 17 20 15 V20 C20 20 18 21 27 30
        """))
        #expect(path == expected)
    }

    @Test func normalizesQuadraticsAndResetsReflectionBetweenFamilies() throws {
        let path = try #require(SVGLinearPath.make("M3 3 q3 6 6 0 t6 0 6 0 S24 6 27 9 T33 15"))
        let expected = try #require(SVGLinearPath.make("""
        M3 3 C5 7 7 7 9 3 C11 -1 13 -1 15 3 C17 7 19 7 21 3 C21 3 24 6 27 9 C27 9 29 11 33 15
        """))
        #expect(path == expected)
    }

    @Test func rejectsInvalidOrUnsupportedPathsWithoutKeepingAPrefix() {
        for data in [
            "", "  ", "L1 2", "Z", "M", "M 3", "M,3 4", "M1,,2", "M1 2,L3 4", "M1 2,", "M1 2 3",
            "M1 2l Z", "M1 2z2 1", "M1 2 C0 0 0 0 4", "M1 2s2 3 5", "M1 2Q5 6", "M1 2T1",
            "M1 2 A10 10 0 1 1 20 30", "M1 2 R1 1", "M. .", "M1. 0", "M--1 0", "M1 +",
            "M1e- 2", "M1e1.2e 2", "M1e999 2", "M-Inf 1", "M0x10 4", "M1 nan", "M1\u{A0}2",
            "M1 2\u{00}", "M1 2\u{0c}L3 4", "M1 2 L3 4!",
        ] {
            #expect(SVGLinearPath.make(data) == nil, "Accepted \(data)")
        }
    }

    @Test func boundsInputSizeSegmentCountAndDerivedCoordinates() {
        #expect(SVGLinearPath.make("M0 0" + String(repeating: " ", count: 65536)) == nil)
        #expect(SVGLinearPath.make("M0 0" + String(repeating: "h1", count: 4096)) == nil)
        #expect(SVGLinearPath.make("M100001 0") == nil)
        #expect(SVGLinearPath.make("M100000 2 h1") == nil)
        #expect(SVGLinearPath.make("M0 0 C0 0 0 0 60000 0 S0 0 0 0") == nil)
        #expect(SVGLinearPath.make("M0 0 Q0 0 -60000 0 T0 0") == nil)
        #expect(SVGLinearPath.make("M99999 0 q2 2 1 1") == nil)
    }
}
