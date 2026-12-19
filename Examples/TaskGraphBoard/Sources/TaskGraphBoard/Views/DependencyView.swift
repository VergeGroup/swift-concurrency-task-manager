import SwiftUI
import TaskGraph

/// Draws the plan's edges behind nodes positioned by dependency depth.
struct DependencyView: View {
  let release: Release
  let finish: (TaskNodeID) -> Void

  var body: some View {
    GeometryReader { geometry in
      let columns = release.plan.layers
      let columnWidth = geometry.size.width / CGFloat(columns.count)
      let cardWidth = columnWidth - 36
      let centers = positions(in: geometry.size, columns: columns)

      ForEach(release.plan.nodes) { node in
        if let end = centers[node.id] {
          ForEach(Array(node.dependencies), id: \.self) { id in
            if let start = centers[id] {
              let middle = (start.x + end.x) / 2
              Path { path in
                path.move(to: CGPoint(x: start.x + cardWidth / 2, y: start.y))
                path.addCurve(
                  to: CGPoint(x: end.x - cardWidth / 2, y: end.y),
                  control1: CGPoint(x: middle, y: start.y),
                  control2: CGPoint(x: middle, y: end.y)
                )
              }
              .stroke(release.remaining[id] == nil ? Color.teal : Color.secondary.opacity(0.35),
                      lineWidth: 1.5)
            }
          }
        }
      }

      ForEach(release.plan.nodes) { node in
        if let point = centers[node.id] {
          taskButton(node)
            .frame(width: cardWidth)
            .position(point)
        }
      }
    }
  }

  private func positions(
    in size: CGSize, columns: [[Release.Plan.Node]]
  ) -> [TaskNodeID: CGPoint] {
    var points: [TaskNodeID: CGPoint] = [:]
    for (column, nodes) in columns.enumerated() {
      for (row, node) in nodes.enumerated() {
        points[node.id] = CGPoint(
          x: (CGFloat(column) + 0.5) * size.width / CGFloat(columns.count),
          y: (CGFloat(row) + 0.5) * size.height / CGFloat(nodes.count)
        )
      }
    }
    return points
  }

  @ViewBuilder
  private func taskButton(_ node: Release.Plan.Node) -> some View {
    let remaining = release.remaining[node.id]
    let done = remaining == nil
    let ready = remaining?.isReady == true
    let tint: Color = done ? .teal : ready ? .indigo : .secondary
    let status = done ? "Done" : ready ? "Ready" : "Waiting"
    let icon = done ? "checkmark.circle.fill" : ready ? "circle" : "clock"

    let card = VStack(alignment: .leading, spacing: 9) {
      HStack {
        Image(systemName: node.key.rawValue)
        Spacer()
        Label(status, systemImage: icon)
          .font(.caption.weight(.medium))
          .foregroundStyle(ready ? Color.indigo : Color.secondary)
      }
      .foregroundStyle(tint)
      Text(node.work).font(.headline)
    }
    .padding(14)
    .frame(maxWidth: .infinity)
    .background(tint.opacity(ready ? 0.10 : 0.05), in: .rect(cornerRadius: 12))
    .overlay {
      RoundedRectangle(cornerRadius: 12)
        .stroke(tint.opacity(ready ? 0.6 : 0.25), lineWidth: ready ? 1.5 : 1)
    }
    .contentShape(.rect)

    if ready {
      Button { finish(node.id) } label: { card }
        .buttonStyle(.plain)
        .accessibilityHint("Mark as complete")
    } else {
      card.accessibilityElement(children: .combine)
    }
  }
}
