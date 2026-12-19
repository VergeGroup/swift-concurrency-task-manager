import SwiftUI
import TaskGraph

/// Positions cards by depth, expanding the canvas when the window is too small.
struct DependencyLayout: Layout {
  /// Associates each subview with the node it represents.
  struct NodeID: LayoutValueKey {
    static let defaultValue: TaskNodeID? = nil
  }

  let size: CGSize
  let card: CGSize
  let centers: [TaskNodeID: CGPoint]

  init(plan: Board.Plan, viewport: CGSize) {
    let columns = plan.layers
    let gap: CGFloat = 52
    let inset: CGFloat = 26
    let count = CGFloat(max(1, columns.count))
    let available = viewport.width - 2 * inset - gap * (count - 1)
    let width = min(204, max(154, available / count))
    let height: CGFloat = 84
    let rows = CGFloat(columns.map(\.count).max() ?? 0)
    let canvas = CGSize(
      width: max(viewport.width, count * (width + gap) - gap + 2 * inset),
      height: max(viewport.height, rows * (height + 22) + 2 * inset)
    )
    var points: [TaskNodeID: CGPoint] = [:]
    for (column, nodes) in columns.enumerated() {
      let x = canvas.width / 2 + (CGFloat(column) - (count - 1) / 2) * (width + gap)
      for (row, node) in nodes.enumerated() {
        let y = canvas.height / 2 + (CGFloat(row) - CGFloat(nodes.count - 1) / 2) * (height + 22)
        points[node.id] = CGPoint(x: x, y: y)
      }
    }
    size = canvas
    card = CGSize(width: width, height: height)
    centers = points
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    size
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    for view in subviews {
      guard let id = view[NodeID.self], let center = centers[id] else { continue }
      view.place(
        at: CGPoint(x: bounds.minX + center.x, y: bounds.minY + center.y),
        anchor: .center, proposal: ProposedViewSize(card)
      )
    }
  }
}
