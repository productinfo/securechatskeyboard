import CoreGraphics

/// A half-open partition of keyboard bounds. Input rows/keys are ordered top-to-bottom/left-to-right.
struct KeyboardHitRegions {
    struct Key: Equatable {
        let row: Int
        let column: Int
    }

    let bounds: CGRect
    private let rowBoundaries: [CGFloat]
    private let columnBoundaries: [[CGFloat]]

    init(bounds: CGRect, keyFrames: [[CGRect]]) {
        self.bounds = bounds
        let rowFrames = keyFrames.map { $0.reduce(CGRect.null) { $0.union($1) } }
        guard !bounds.isEmpty, !bounds.isInfinite, !keyFrames.isEmpty,
              keyFrames.allSatisfy({ row in
                  !row.isEmpty && row.allSatisfy { !$0.isEmpty && bounds.contains($0) }
                      && zip(row, row.dropFirst()).allSatisfy { $0.maxX <= $1.minX }
              }),
              zip(rowFrames, rowFrames.dropFirst()).allSatisfy({ $0.maxY <= $1.minY })
        else {
            rowBoundaries = []
            columnBoundaries = []
            return
        }

        rowBoundaries = zip(rowFrames, rowFrames.dropFirst()).map { ($0.maxY + $1.minY) / 2 }
        columnBoundaries = keyFrames.map { row in
            zip(row, row.dropFirst()).map { ($0.maxX + $1.minX) / 2 }
        }
    }

    /// Shared boundaries belong to the key on the right / row below; outer max edges are excluded.
    func key(at point: CGPoint) -> Key? {
        guard !columnBoundaries.isEmpty, bounds.contains(point) else { return nil }
        let row = rowBoundaries.firstIndex { point.y < $0 } ?? rowBoundaries.count
        let columns = columnBoundaries[row]
        let column = columns.firstIndex { point.x < $0 } ?? columns.count
        return Key(row: row, column: column)
    }
}
