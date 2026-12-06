import CoreGraphics
import XCTest
@testable import SecureChatKeyboard

final class KeyboardHitRegionsTests: XCTestCase {
    private enum Mode: CaseIterable { case letters, numbers, symbols }
    private let widths: [CGFloat] = [320, 375, 430, 768]

    // Mirrors the visual constraints, not the hit-region algorithm.
    private func frames(width: CGFloat, mode: Mode) -> [[CGRect]] {
        let height: CGFloat = (216 - 6 - 3 - 3 * 11) / 4
        func row(_ widths: [CGFloat], index: Int, inset: CGFloat = 0) -> [CGRect] {
            var x: CGFloat = 3 + inset
            return widths.map { width in
                defer { x += width + 6 }
                return CGRect(x: x, y: 6 + CGFloat(index) * (height + 11), width: width, height: height)
            }
        }
        let inset: CGFloat = mode == .letters ? 12 : 0
        let thirdRowCount = mode == .letters ? 7 : 5
        let thirdRowWidth = (width - 6 - 88 - CGFloat(thirdRowCount + 1) * 6) / CGFloat(thirdRowCount)
        return [
            row(Array(repeating: (width - 6 - 9 * 6) / 10, count: 10), index: 0),
            row(Array(repeating: (width - 6 - inset * 2 - 9 * 6) / 10, count: 10), index: 1, inset: inset),
            row([44] + Array(repeating: thirdRowWidth, count: thirdRowCount) + [44], index: 2),
            row([44, 44, width - 6 - 44 - 44 - 53 - 3 * 6, 53], index: 3),
        ]
    }

    // Independent oracle: nearest visible interval, breaking equal distances toward the next key/row.
    private func nearest(_ coordinate: CGFloat, intervals: [(CGFloat, CGFloat)]) -> Int {
        var result = 0
        var best = CGFloat.infinity
        for (index, interval) in intervals.enumerated() {
            let distance = max(interval.0 - coordinate, coordinate - interval.1, 0)
            if distance <= best {
                best = distance
                result = index
            }
        }
        return result
    }

    func testEverySampleInsideBoundsHasExactlyOneExpectedOwner() {
        for width in widths {
            for mode in Mode.allCases {
                let keys = frames(width: width, mode: mode)
                let regions = KeyboardHitRegions(
                    bounds: CGRect(x: 0, y: 0, width: width, height: 216), keyFrames: keys
                )
                let vertical = keys.map { ($0[0].minY, $0[0].maxY) }
                let horizontal = keys.map { $0.map { ($0.minX, $0.maxX) } }
                for y in stride(from: CGFloat(0.25), to: 216, by: 1) {
                    let row = nearest(y, intervals: vertical)
                    for x in stride(from: CGFloat(0.25), to: width, by: 1) {
                        let expected = KeyboardHitRegions.Key(row: row, column: nearest(x, intervals: horizontal[row]))
                        let actual = regions.key(at: CGPoint(x: x, y: y))
                        guard actual == expected else {
                            return XCTFail("Owner mismatch at \(x),\(y), width \(width), mode \(mode): \(String(describing: actual))")
                        }
                    }
                }
            }
        }
    }

    func testHorizontalGapsSplitAtMidpointIncludingExactBoundary() {
        for width in widths {
            for mode in Mode.allCases {
                let keys = frames(width: width, mode: mode)
                let regions = KeyboardHitRegions(
                    bounds: CGRect(x: 0, y: 0, width: width, height: 216), keyFrames: keys
                )
                for (row, frames) in keys.enumerated() {
                    for column in 0..<(frames.count - 1) {
                        let left = frames[column]
                        let right = frames[column + 1]
                        let boundary = (left.maxX + right.minX) / 2
                        for x in [left.maxX, boundary.nextDown] {
                            XCTAssertEqual(regions.key(at: CGPoint(x: x, y: left.midY)), .init(row: row, column: column))
                        }
                        for x in [boundary, boundary.nextUp, right.minX] {
                            XCTAssertEqual(regions.key(at: CGPoint(x: x, y: left.midY)), .init(row: row, column: column + 1))
                        }
                    }
                }
            }
        }
    }

    func testVerticalGapsSplitAtMidpointAcrossIndentedAndSpecialRows() {
        for width in widths {
            for mode in Mode.allCases {
                let keys = frames(width: width, mode: mode)
                let regions = KeyboardHitRegions(
                    bounds: CGRect(x: 0, y: 0, width: width, height: 216), keyFrames: keys
                )
                for row in 0..<3 {
                    let upper = keys[row][0]
                    let lower = keys[row + 1][0]
                    let boundary = (upper.maxY + lower.minY) / 2
                    for x: CGFloat in [0, 49, 100, width / 2, width.nextDown] {
                        for y in [upper.maxY, boundary.nextDown] {
                            XCTAssertEqual(regions.key(at: CGPoint(x: x, y: y))?.row, row)
                        }
                        for y in [boundary, boundary.nextUp, lower.minY] {
                            XCTAssertEqual(regions.key(at: CGPoint(x: x, y: y))?.row, row + 1)
                        }
                    }
                }
            }
        }
    }

    func testMarginsAndOuterEdgesStopAtKeyboardBounds() {
        for width in widths {
            let keys = frames(width: width, mode: .letters)
            let regions = KeyboardHitRegions(
                bounds: CGRect(x: 0, y: 0, width: width, height: 216), keyFrames: keys
            )
            XCTAssertEqual(regions.key(at: .zero), .init(row: 0, column: 0))
            XCTAssertEqual(regions.key(at: CGPoint(x: width.nextDown, y: 0)), .init(row: 0, column: 9))
            XCTAssertEqual(regions.key(at: CGPoint(x: 0, y: CGFloat(216).nextDown)), .init(row: 3, column: 0))
            XCTAssertEqual(regions.key(at: CGPoint(x: width.nextDown, y: CGFloat(216).nextDown)), .init(row: 3, column: 3))
            XCTAssertEqual(regions.key(at: CGPoint(x: 1, y: keys[1][0].midY)), .init(row: 1, column: 0))
            XCTAssertEqual(regions.key(at: CGPoint(x: width - 1, y: keys[1][0].midY)), .init(row: 1, column: 9))
            for point in [
                CGPoint(x: -0.01, y: 20), CGPoint(x: width, y: 20),
                CGPoint(x: width + 1, y: 20), CGPoint(x: 20, y: -0.01),
                CGPoint(x: 20, y: -40), CGPoint(x: 20, y: 216),
                CGPoint(x: 20, y: 217),
            ] {
                XCTAssertNil(regions.key(at: point))
            }
        }
    }

    func testSpaceDoesNotStealGlobeOrReturnAndSpecialKeysKeepTheirCenters() {
        for width in widths {
            for mode in Mode.allCases {
                let keys = frames(width: width, mode: mode)
                let regions = KeyboardHitRegions(
                    bounds: CGRect(x: 0, y: 0, width: width, height: 216), keyFrames: keys
                )
                for row in [2, 3] {
                    for (column, frame) in keys[row].enumerated() {
                        XCTAssertEqual(regions.key(at: CGPoint(x: frame.midX, y: frame.midY)), .init(row: row, column: column))
                    }
                }
                let space = keys[3][2]
                XCTAssertEqual(regions.key(at: CGPoint(x: space.minX - 5, y: space.midY)), .init(row: 3, column: 1))
                XCTAssertEqual(regions.key(at: CGPoint(x: space.minX - 3, y: space.midY)), .init(row: 3, column: 2))
                XCTAssertEqual(regions.key(at: CGPoint(x: space.maxX + 3, y: space.midY)), .init(row: 3, column: 3))
                XCTAssertEqual(regions.key(at: CGPoint(x: space.maxX + 5, y: space.midY)), .init(row: 3, column: 3))
            }
        }
    }

    func testEmptyAndUnlaidOutGeometryDoesNotProduceKeys() {
        let bounds = CGRect(x: 0, y: 0, width: 375, height: 216)
        for keys: [[CGRect]] in [[], [[]], [[.zero]], [[CGRect(x: 3, y: 6, width: 20, height: 0)]]] {
            XCTAssertNil(KeyboardHitRegions(bounds: bounds, keyFrames: keys).key(at: CGPoint(x: 10, y: 10)))
        }
        for emptyBounds in [CGRect.zero, .null, .infinite] {
            XCTAssertNil(KeyboardHitRegions(bounds: emptyBounds, keyFrames: frames(width: 375, mode: .letters)).key(at: .zero))
        }
        let frame = CGRect(x: 3, y: 6, width: 40, height: 42)
        for invalidKeys in [[[frame, frame]], [[frame], [frame]], [[frame.offsetBy(dx: -10, dy: 0)]]] {
            XCTAssertNil(KeyboardHitRegions(bounds: bounds, keyFrames: invalidKeys).key(at: CGPoint(x: 10, y: 10)))
        }
    }

    func testRecomputingAfterModeAndWidthChangesUsesNewGeometry() {
        var regions = KeyboardHitRegions(
            bounds: CGRect(x: 0, y: 0, width: 320, height: 216), keyFrames: frames(width: 320, mode: .letters)
        )
        XCTAssertEqual(regions.key(at: CGPoint(x: 50, y: 20)), .init(row: 0, column: 1))
        XCTAssertEqual(regions.key(at: CGPoint(x: 319, y: 130)), .init(row: 2, column: 8))
        XCTAssertNil(regions.key(at: CGPoint(x: 767, y: 130)))
        for mode in [Mode.numbers, .symbols] {
            regions = KeyboardHitRegions(
                bounds: CGRect(x: 0, y: 0, width: 768, height: 216), keyFrames: frames(width: 768, mode: mode)
            )
            XCTAssertEqual(regions.key(at: CGPoint(x: 50, y: 20)), .init(row: 0, column: 0))
            XCTAssertEqual(regions.key(at: CGPoint(x: 767, y: 130)), .init(row: 2, column: 6))
        }
        regions = KeyboardHitRegions(
            bounds: CGRect(x: 0, y: 0, width: 320, height: 216), keyFrames: frames(width: 320, mode: .letters)
        )
        XCTAssertEqual(regions.key(at: CGPoint(x: 319, y: 130)), .init(row: 2, column: 8))
        XCTAssertNil(regions.key(at: CGPoint(x: 767, y: 130)))
    }

    func testNonzeroBoundsOrigin() {
        let keys = frames(width: 375, mode: .letters).map { $0.map { $0.offsetBy(dx: 20, dy: 30) } }
        let regions = KeyboardHitRegions(bounds: CGRect(x: 20, y: 30, width: 375, height: 216), keyFrames: keys)
        XCTAssertEqual(regions.key(at: CGPoint(x: 20, y: 30)), .init(row: 0, column: 0))
        XCTAssertEqual(regions.key(at: CGPoint(x: 394.99, y: 245.99)), .init(row: 3, column: 3))
        XCTAssertNil(regions.key(at: CGPoint(x: 19.99, y: 30)))
        XCTAssertNil(regions.key(at: CGPoint(x: 20, y: 29.99)))
        XCTAssertNil(regions.key(at: CGPoint(x: 395, y: 30)))
    }
}
