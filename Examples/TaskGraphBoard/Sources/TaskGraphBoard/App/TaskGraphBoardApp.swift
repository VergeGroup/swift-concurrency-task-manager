import SwiftUI

/// A single, manually operated board with no background executor.
@main
struct TaskGraphBoardApp: App {
  @State private var release = Release()

  var body: some Scene {
    Window("TaskGraph", id: "board") {
      BoardView(release: $release)
    }
    .windowResizability(.contentMinSize)
    .defaultSize(width: 950, height: 490)
  }
}
