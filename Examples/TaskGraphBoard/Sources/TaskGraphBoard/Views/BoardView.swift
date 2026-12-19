import SwiftUI
import TaskGraph

/// Edits a plan and advances its working copy without an executor.
struct BoardView: View {
  @Binding var board: Board
  @State private var history: [Board] = []
  @State private var newTitle = ""
  @FocusState private var addingTask: Bool
  @State private var errorMessage: String?
  @State private var justSaved = false
  @AppStorage("snapshot") private var snapshot = Data()

  var body: some View {
    VStack(spacing: 0) {
      if let node = board.selectedNode {
        HStack(spacing: 0) {
          VStack(spacing: 0) {
            HStack(spacing: 24) {
              composer
              Spacer(minLength: 0)
              progress
            }
            .padding(20)

            DependencyView(board: board, selection: $board.selection, edit: edit)

            Text("Select a task to edit it. Drag a prerequisite onto the task that needs it.")
              .foregroundStyle(.secondary)
              .padding(.vertical, 16)
          }
          Divider()
          TaskInspector(board: board, node: node, edit: edit)
            .frame(width: 270)
        }
      } else {
        VStack(spacing: 16) {
          Image(systemName: "point.3.connected.trianglepath.dotted")
            .font(.system(size: 42, weight: .light))
            .foregroundStyle(.indigo)
          Text("Build a task graph").font(.largeTitle.bold())
          Text("Add tasks, connect them, then complete each one as it becomes ready.")
            .foregroundStyle(.secondary)
          composer.padding(.top, 8)
          Button("Load Podcast Example") { replace(with: .podcast) }
            .buttonStyle(.link)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }

      if !board.plan.isEmpty || !history.isEmpty {
        Divider()
        footer
      }
    }
    .frame(minWidth: 900, minHeight: 530)
    .defaultFocus($addingTask, true)
    .onChange(of: board) { justSaved = false }
    .toolbar {
      Button(justSaved ? "Saved" : "Save", systemImage: justSaved ? "checkmark" : "square.and.arrow.down") {
        do {
          snapshot = try JSONEncoder().encode(board)
          justSaved = true
        } catch {
          errorMessage = error.localizedDescription
        }
      }
      .keyboardShortcut("s")
      .help("Save this graph and its progress locally")
      .disabled(board.plan.isEmpty)
      Button("Restore", systemImage: "clock.arrow.circlepath") {
        do {
          replace(with: try JSONDecoder().decode(Board.self, from: snapshot))
        } catch {
          errorMessage = error.localizedDescription
        }
      }
      .keyboardShortcut("r")
      .help("Restore the last saved graph and its progress")
      .disabled(snapshot.isEmpty)
    }
    .alert("Cannot Update Graph", isPresented: Binding(
      get: { errorMessage != nil },
      set: { if !$0 { errorMessage = nil } }
    )) {
      Button("OK") {}
    } message: {
      Text(errorMessage ?? "")
    }
  }

  private var composer: some View {
    HStack {
      TextField("New task name", text: $newTitle)
        .textFieldStyle(.roundedBorder)
        .frame(minWidth: 150, idealWidth: 230, maxWidth: 260)
        .focused($addingTask)
        .onSubmit(addTask)
      Button("Add Task", systemImage: "plus", action: addTask)
        .buttonStyle(.borderedProminent)
        .disabled(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    .controlSize(.large)
  }

  private var progress: some View {
    let total = board.plan.count
    let done = total - board.remaining.count
    return VStack(alignment: .trailing, spacing: 6) {
      Text(done == total ? "All tasks complete" : "\(done) of \(total) complete")
        .font(.headline.monospacedDigit())
      ProgressView(value: Double(done), total: Double(total))
        .tint(.teal)
        .accessibilityHidden(true)
        .frame(width: 145)
    }
  }

  private var footer: some View {
    HStack(spacing: 12) {
      Button("New Graph", systemImage: "doc.badge.plus") {
        newTitle = ""
        replace(with: Board(plan: .init()))
        addingTask = true
      }
      .keyboardShortcut("n")
      .disabled(board.plan.isEmpty)
      if !board.plan.isEmpty {
        Button("Load Example") { replace(with: .podcast) }
        Spacer()
        let ready = board.remaining.readyIDs.count
        Label("\(ready) ready", systemImage: "circle").foregroundStyle(.indigo)
        Label("\(board.remaining.count - ready) waiting", systemImage: "clock")
          .foregroundStyle(.secondary)
      }
      Spacer()
      Button("Undo", systemImage: "arrow.uturn.backward") {
        if let previous = history.popLast() { board = previous }
      }
      .keyboardShortcut("z")
      .disabled(history.isEmpty)
      Button("Reset Progress") { edit(.resetProgress) }
        .disabled(board.remaining.count == board.plan.count)
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 14)
  }

  private func addTask() {
    edit(.add(newTitle))
    newTitle = ""
    addingTask = true
  }

  private func edit(_ change: Board.Edit) {
    do {
      var next = board
      try next.apply(change)
      replace(with: next)
    } catch TaskGraphError.cyclicDependency {
      errorMessage = "That link would make a task depend on itself."
    } catch {
      errorMessage = error.localizedDescription
    }
  }

  private func replace(with next: Board) {
    guard next != board else { return }
    history.append(board)
    board = next
  }
}
