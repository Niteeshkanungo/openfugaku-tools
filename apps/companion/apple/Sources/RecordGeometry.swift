import Foundation

/// The focus grid is one-based. Both taps and reticles use picture-local coordinates.
struct RecordFocusGrid {
  let size: CGSize
  let columns: UInt8
  let rows: UInt8
  let mirror: Bool
  let flip: Bool

  private func transform(_ point: CGPoint) -> CGPoint {
    CGPoint(x: mirror ? size.width - point.x : point.x,
            y: flip ? size.height - point.y : point.y)
  }

  func cell(at point: CGPoint) -> (column: UInt8, row: UInt8)? {
    guard columns > 0, rows > 0, size.width > 0, size.height > 0,
          (0...size.width).contains(point.x), (0...size.height).contains(point.y)
    else { return nil }
    let p = transform(point)
    return (UInt8(min(Int(columns), Int(p.x / size.width * CGFloat(columns)) + 1)),
            UInt8(min(Int(rows), Int(p.y / size.height * CGFloat(rows)) + 1)))
  }

  func center(column: UInt8, row: UInt8) -> CGPoint? {
    guard column > 0, row > 0, column <= columns, row <= rows else { return nil }
    return transform(CGPoint(x: (CGFloat(column) - 0.5) * size.width / CGFloat(columns),
                             y: (CGFloat(row) - 0.5) * size.height / CGFloat(rows)))
  }
}
