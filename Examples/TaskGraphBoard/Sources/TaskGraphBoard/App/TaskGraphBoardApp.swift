import SwiftUI

/// A single, manually operated board with no background executor.
@main
struct TaskGraphBoardApp: App {
  @State private var board = Board(plan: .init())

  var body: some Scene {
    Window("TaskGraph", id: "board") {
      BoardView(board: $board)
    }
    .windowResizability(.contentMinSize)
    .defaultSize(width: 1160, height: 640)
  }
}
