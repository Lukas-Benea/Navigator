import Foundation

public struct SelectionCursor: Sendable {
  public private(set) var anchor: URL?
  public private(set) var lead: URL?
  public init() {}

  public mutating func select(
    _ item: URL, in order: [URL], current: Set<URL>, spanning: Bool, toggling: Bool
  ) -> Set<URL> {
    guard let index = order.firstIndex(of: item) else { return current }
    let previous = lead
    lead = item
    if spanning {
      let base = anchor ?? previous ?? order.first(where: current.contains) ?? item
      let start = order.firstIndex(of: base) ?? index
      anchor = order[start]
      let range = Set(order[min(start, index)...max(start, index)])
      return toggling ? current.union(range) : range
    }
    anchor = item
    if toggling {
      var changed = current
      if changed.remove(item) == nil { changed.insert(item) }
      return changed
    }
    return [item]
  }
}

public enum IconDirection: Sendable { case left, right, up, down }

extension IconGrid {
  public static func neighbor(from index: Int, points: [CGPoint], direction: IconDirection) -> Int?
  {
    guard points.indices.contains(index) else { return points.indices.first }
    let start = points[index]
    var best: (score: CGFloat, index: Int)?
    for (n, candidate) in points.enumerated() where n != index {
      let dx = candidate.x - start.x
      let dy = candidate.y - start.y
      let axis: CGFloat
      let cross: CGFloat
      switch direction {
      case .left: (axis, cross) = (-dx, abs(dy))
      case .right: (axis, cross) = (dx, abs(dy))
      case .up: (axis, cross) = (-dy, abs(dx))
      case .down: (axis, cross) = (dy, abs(dx))
      }
      guard axis > 0.5 else { continue }
      let score = axis + cross * 3
      if best == nil || score < (best?.score ?? .infinity) { best = (score, n) }
    }
    return best?.index
  }

  public static func groupOffset(
    from origins: [CGPoint], lead: CGPoint, requested: CGSize, pitch: CGFloat, snap: Bool
  ) -> CGSize {
    let clamped = aligned(
      CGPoint(x: lead.x + requested.width, y: lead.y + requested.height),
      pitch: pitch, snap: snap)
    let minX = origins.map(\.x).min() ?? lead.x
    let minY = origins.map(\.y).min() ?? lead.y
    return CGSize(
      width: max(pitch / 2 - minX, clamped.x - lead.x),
      height: max(pitch / 2 - minY, clamped.y - lead.y))
  }
}
