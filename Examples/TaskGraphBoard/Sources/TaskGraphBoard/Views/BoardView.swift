import SwiftUI
import TaskGraph

/// The user is the only consumer of this graph.
struct BoardView: View {
  @Binding var release: Release
  @State private var history: [Release] = []
  @State private var errorMessage: String?
  @AppStorage("snapshot") private var snapshot = Data()

  var body: some View {
    VStack(alignment: .leading, spacing: 22) {
      HStack {
        VStack(alignment: .leading, spacing: 6) {
          Text("Podcast release").font(.largeTitle.bold())
          Text(release.remaining.isEmpty
            ? "All tasks are complete."
            : "Click a ready task to mark it complete.")
            .foregroundStyle(.secondary)
        }
        Spacer()
        VStack(alignment: .trailing, spacing: 7) {
          let total = release.plan.count
          let done = total - release.remaining.count
          Text("\(done) of \(total) complete")
            .font(.headline.monospacedDigit())
          HStack(spacing: 3) {
            ForEach(0..<total, id: \.self) { index in
              Capsule()
                .fill(index < done ? Color.teal : Color.secondary.opacity(0.2))
            }
          }
          .frame(width: 162, height: 6)
          .accessibilityHidden(true)
        }
      }

      DependencyView(release: release) { id in
        do {
          let old = release
          try release.remaining.finish(id)
          history.append(old)
        } catch {
          errorMessage = error.localizedDescription
        }
      }

      Divider()

      HStack(spacing: 20) {
        Label("\(release.remaining.readyIDs.count) ready", systemImage: "circle")
          .foregroundStyle(.indigo)
        Label("\(release.remaining.count - release.remaining.readyIDs.count) waiting",
              systemImage: "clock")
          .foregroundStyle(.secondary)
        Spacer()
        if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
        Button("Undo", systemImage: "arrow.uturn.backward") {
          if let previous = history.popLast() { release = previous }
        }
        .keyboardShortcut("z")
        .disabled(history.isEmpty)
        Button("Reset") {
          history.append(release)
          release.remaining = release.plan
        }
        .disabled(release.remaining.count == release.plan.count)
      }
    }
    .padding(28)
    .frame(minWidth: 840, minHeight: 490)
    .toolbar {
      Button("Save", systemImage: "square.and.arrow.down") {
        do {
          snapshot = try JSONEncoder().encode(release)
          errorMessage = nil
        } catch {
          errorMessage = error.localizedDescription
        }
      }
      .keyboardShortcut("s")
      Button("Restore", systemImage: "clock.arrow.circlepath") {
        do {
          let saved = try JSONDecoder().decode(Release.self, from: snapshot)
          history.append(release)
          release = saved
          errorMessage = nil
        } catch {
          errorMessage = error.localizedDescription
        }
      }
      .keyboardShortcut("r")
      .disabled(snapshot.isEmpty)
    }
  }
}
