import SwiftUI
import TaskGraph

/// Edits the selected task's incoming edges and shows what still blocks it.
struct TaskInspector: View {
  let board: Board
  let node: Board.Plan.Node
  let edit: (Board.Edit) -> Void

  @State private var renaming = false
  @State private var title = ""

  var body: some View {
    let pending = board.remaining[node.id]
    let descendants = board.plan.descendants(of: node.id)
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Label(node.work, systemImage: node.key.rawValue)
          .font(.title3.bold())
          .lineLimit(2)
          .help(node.work)
        Spacer()
        Button("Rename Task", systemImage: "pencil") {
          title = node.work
          renaming = true
        }
        .labelStyle(.iconOnly)
        .help("Rename task")
      }

      if let pending {
        if pending.isReady {
          Button("Complete Task", systemImage: "checkmark.circle") {
            edit(.finish(node.id))
          }
          .buttonStyle(.borderedProminent)
        } else {
          let count = pending.dependencies.count
          Label(count == 1 ? "Waiting for 1 task" : "Waiting for \(count) tasks", systemImage: "clock")
            .foregroundStyle(.secondary)
        }
      } else {
        Label("Complete", systemImage: "checkmark.circle.fill").foregroundStyle(.teal)
      }

      Divider()
      HStack {
        Text("Depends on").font(.headline)
        Spacer()
        Text("\(node.dependencies.count)").foregroundStyle(.secondary).monospacedDigit()
      }
      if board.plan.count == 1 {
        Text("Add another task to connect a prerequisite.")
          .foregroundStyle(.secondary)
        Spacer()
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 12) {
            ForEach(board.plan.nodes) { other in
              if other.id != node.id {
                dependency(other, disabled: descendants.contains(other.id))
              }
            }
          }
          .padding(.vertical, 3)
        }
        .id(node.id)
        if !descendants.isEmpty {
          Text("Unavailable tasks already depend on this task.")
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        if pending == nil && !board.remaining.isEmpty {
          Text("An unfinished prerequisite reopens this task and its dependents.")
            .font(.callout)
            .foregroundStyle(.secondary)
        }
      }

      Divider()
      Button("Delete Task", systemImage: "trash", role: .destructive) {
        edit(.delete(node.id))
      }
      .help("Delete this task and pass its prerequisites to its dependents")
    }
    .padding(20)
    .frame(maxHeight: .infinity, alignment: .topLeading)
    .background(.background)
    .alert("Rename Task", isPresented: $renaming) {
      TextField("Task name", text: $title)
      Button("Cancel", role: .cancel) {}
      Button("Rename") { edit(.rename(node.id, title)) }
        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
  }

  private func dependency(_ other: Board.Plan.Node, disabled: Bool) -> some View {
    Toggle(isOn: Binding(
      get: { node.dependencies.contains(other.id) },
      set: { edit(.setDependency(other.id, for: node.id, required: $0)) }
    )) {
      HStack {
        Text(other.work).lineLimit(2)
        Spacer()
        if disabled {
          Image(systemName: "arrow.turn.down.right").accessibilityLabel("Downstream task")
        } else if board.remaining[other.id] == nil {
          Image(systemName: "checkmark.circle.fill").foregroundStyle(.teal)
            .accessibilityLabel("Complete")
        }
      }
      .contentShape(.rect)
    }
    .toggleStyle(.checkbox)
    .disabled(disabled)
    .help(disabled ? "\(other.work) already depends on this task" : other.work)
  }
}
