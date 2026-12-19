import SwiftUI
import TaskGraph

/// Draws the entire plan so finishing tasks never moves the remaining cards.
struct DependencyView: View {
  let board: Board
  @Binding var selection: TaskNodeID?
  let edit: (Board.Edit) -> Void

  var body: some View {
    GeometryReader { geometry in
      let layout = DependencyLayout(plan: board.plan, viewport: geometry.size)
      let selected = board.selectedNode?.id
      ScrollViewReader { reader in
        ScrollView([.horizontal, .vertical]) {
          layout {
            ForEach(board.plan.nodes) { node in
              TaskCard(
                node: node,
                pending: board.remaining[node.id],
                selected: node.id == selected,
                select: { selection = node.id },
                edit: edit
              )
              .layoutValue(key: DependencyLayout.NodeID.self, value: node.id)
              .id(node.id)
            }
          }
          .background { connections(layout, selection: selected) }
        }
        .onChange(of: selected.flatMap { layout.centers[$0] }, initial: true) {
          if let selected { reader.scrollTo(selected, anchor: .center) }
        }
      }
    }
  }

  private func connections(_ layout: DependencyLayout, selection: TaskNodeID?) -> some View {
    Canvas { context, _ in
      for node in board.plan.nodes {
        guard let target = layout.centers[node.id] else { continue }
        for id in node.dependencies {
          guard let source = layout.centers[id] else { continue }
          let start = CGPoint(x: source.x + layout.card.width / 2, y: source.y)
          let end = CGPoint(x: target.x - layout.card.width / 2, y: target.y)
          let selected = node.id == selection || id == selection
          let color: Color = board.remaining[id] == nil ? .teal : selected ? .indigo : .secondary
          context.stroke(
            connection(from: start, to: end, cardWidth: layout.card.width),
            with: .color(color.opacity(selected ? 0.9 : 0.45)),
            lineWidth: selected ? 2 : 1.5
          )
        }
      }
    }
    .accessibilityHidden(true)
    .allowsHitTesting(false)
  }

  /// Route links that skip columns above the cards they would otherwise cross.
  private func connection(from start: CGPoint, to end: CGPoint, cardWidth: CGFloat) -> Path {
    Path { path in
      path.move(to: start)
      if end.x - start.x > cardWidth {
        let left = CGPoint(x: start.x + 20, y: 16)
        let right = CGPoint(x: end.x - 20, y: 16)
        path.addArc(tangent1End: CGPoint(x: left.x, y: start.y), tangent2End: left, radius: 10)
        path.addArc(tangent1End: left, tangent2End: right, radius: 10)
        path.addArc(tangent1End: right, tangent2End: CGPoint(x: right.x, y: end.y), radius: 10)
        path.addArc(tangent1End: CGPoint(x: right.x, y: end.y), tangent2End: end, radius: 10)
        path.addLine(to: end)
      } else {
        let middle = (start.x + end.x) / 2
        path.addCurve(
          to: end,
          control1: CGPoint(x: middle, y: start.y),
          control2: CGPoint(x: middle, y: end.y)
        )
      }
      path.move(to: CGPoint(x: end.x - 6, y: end.y - 4))
      path.addLine(to: end)
      path.addLine(to: CGPoint(x: end.x - 6, y: end.y + 4))
    }
  }
}
